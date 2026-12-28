import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../core/app_language.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../domain/audio_library_category.dart';
import 'dlsite_metadata_query.dart';
import 'dlsite_metadata_service.dart';
import 'library_facade.dart';
import 'remote_library_controller.dart';

enum DlsiteMetadataBatchLookupStatus {
  searching,
  found,
  confirmed,
  applied,
  saveFailed,
  notFound,
  failed,
}

enum DlsiteMetadataBatchFilter { all, review, confirmed, failed }

final class DlsiteMetadataBatchItem {
  const DlsiteMetadataBatchItem({
    required this.entry,
    required this.query,
    required this.status,
    this.candidates = const <DlsiteMetadata>[],
    this.confirmedMetadata,
    this.saveCover,
    this.error,
    this.isExcluded = false,
  });

  final AudioLibraryCategoryEntry entry;
  final DlsiteMetadataQuery query;
  final DlsiteMetadataBatchLookupStatus status;
  final List<DlsiteMetadata> candidates;
  final DlsiteMetadata? confirmedMetadata;
  final bool? saveCover;
  final Object? error;
  final bool isExcluded;

  bool get isReviewable =>
      !isExcluded &&
      (status == DlsiteMetadataBatchLookupStatus.found ||
          status == DlsiteMetadataBatchLookupStatus.confirmed ||
          status == DlsiteMetadataBatchLookupStatus.saveFailed);

  bool get isReadyToApply =>
      !isExcluded &&
      confirmedMetadata != null &&
      (status == DlsiteMetadataBatchLookupStatus.confirmed ||
          status == DlsiteMetadataBatchLookupStatus.saveFailed);

  bool get isSingleExactMatch =>
      !isExcluded &&
      status == DlsiteMetadataBatchLookupStatus.found &&
      candidates.length == 1;

  List<DlsiteMetadata> get reviewCandidates {
    final confirmedMetadata = this.confirmedMetadata;
    if (confirmedMetadata == null) return candidates;
    return List<DlsiteMetadata>.unmodifiable(<DlsiteMetadata>[
      confirmedMetadata,
      ...candidates.where((candidate) => candidate != confirmedMetadata),
    ]);
  }

  DlsiteMetadataBatchItem copyWith({
    DlsiteMetadataBatchLookupStatus? status,
    List<DlsiteMetadata>? candidates,
    Object? confirmedMetadata = _unset,
    Object? saveCover = _unset,
    Object? error,
    bool clearError = false,
    bool? isExcluded,
  }) => DlsiteMetadataBatchItem(
    entry: entry,
    query: query,
    status: status ?? this.status,
    candidates: candidates ?? this.candidates,
    confirmedMetadata: confirmedMetadata == _unset
        ? this.confirmedMetadata
        : confirmedMetadata as DlsiteMetadata?,
    saveCover: saveCover == _unset ? this.saveCover : saveCover as bool?,
    error: clearError ? null : (error ?? this.error),
    isExcluded: isExcluded ?? this.isExcluded,
  );
}

const Object _unset = Object();

typedef DlsiteMetadataBatchLookup =
    Future<List<DlsiteMetadata>> Function(DlsiteMetadataQuery query);
typedef DlsiteMetadataBatchApply =
    Future<void> Function(DlsiteMetadataBatchItem item);

final class DlsiteMetadataBatchApplyResult {
  const DlsiteMetadataBatchApplyResult({
    required this.savedCount,
    required this.skippedCount,
    required this.failedCount,
    this.saveFailedCount = 0,
  });

  final int savedCount;
  final int skippedCount;
  final int failedCount;
  final int saveFailedCount;
}

final class DlsiteMetadataBatchSession extends ChangeNotifier {
  DlsiteMetadataBatchSession({
    required Iterable<AudioLibraryCategoryEntry> entries,
    required DlsiteMetadataBatchLookup lookup,
    DlsiteMetadataBatchLookup? forceRefreshLookup,
    DlsiteMetadataBatchApply? apply,
    void Function()? onApplyCompleted,
    this.maxConcurrentLookups = 3,
  }) : assert(maxConcurrentLookups > 0),
       _lookup = lookup,
       _forceRefreshLookup = forceRefreshLookup,
       _apply = apply,
       _onApplyCompleted = onApplyCompleted,
       _items = entries
           .map((entry) {
             final query = DlsiteMetadataQuery.fromDetail(entry.detail);
             return DlsiteMetadataBatchItem(
               entry: entry,
               query: query,
               status: query.hasQuery
                   ? DlsiteMetadataBatchLookupStatus.searching
                   : DlsiteMetadataBatchLookupStatus.notFound,
             );
           })
           .toList(growable: false) {
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      _countItem(item, 1);
      final filter = _filterFor(item);
      if (filter != null) _filteredItems[filter]!.add(i);
    }
  }

  factory DlsiteMetadataBatchSession.forLibrary({
    required Iterable<AudioLibraryCategoryEntry> entries,
    required LibraryFacade library,
    required AppLanguage language,
  }) {
    Future<List<DlsiteMetadata>> runLookup(
      DlsiteMetadataQuery query, {
      required bool forceRefresh,
    }) {
      final rjCode = query.rjCode;
      return rjCode == null
          ? library.searchPreferredMetadataByTitles(
              query.searchTitles,
              language: language,
              forceRefresh: forceRefresh,
            )
          : library
                .fetchPreferredMetadata(
                  rjCode,
                  language: language,
                  forceRefresh: forceRefresh,
                )
                .then((metadata) => <DlsiteMetadata>[metadata]);
    }

    return DlsiteMetadataBatchSession(
      entries: entries,
      lookup: (query) => runLookup(query, forceRefresh: false),
      forceRefreshLookup: (query) => runLookup(query, forceRefresh: true),
      apply: (item) async {
        final metadata = item.confirmedMetadata;
        if (metadata == null) return;
        final loaded = await library.loadAudioDetail(item.entry.target);
        final latestDetail =
            loaded.detail.updatedAt != null ||
                loaded.detail.createdAt != null ||
                !loaded.detail.hasNoMetadata ||
                loaded.detail.cardCoverPath != null ||
                loaded.detail.cardCoverSelected
            ? loaded.detail
            : item.entry.detail;
        await library.applyDlsiteMetadata(
          latestDetail,
          metadata,
          saveCover: item.saveCover ?? false,
          language: language,
          deferCategoryUpdate: true,
        );
      },
      onApplyCompleted: library.flushMetadataUpdates,
    );
  }

  factory DlsiteMetadataBatchSession.forRemoteSource({
    required Iterable<AudioLibraryCategoryEntry> entries,
    required LibraryFacade library,
    required RemoteLibraryController remoteController,
    required String sourceId,
    required AppLanguage language,
  }) {
    Future<List<DlsiteMetadata>> runLookup(
      DlsiteMetadataQuery query, {
      required bool forceRefresh,
    }) {
      final rjCode = query.rjCode;
      return rjCode == null
          ? library.searchPreferredMetadataByTitles(
              query.searchTitles,
              language: language,
              forceRefresh: forceRefresh,
            )
          : library
                .fetchPreferredMetadata(
                  rjCode,
                  language: language,
                  forceRefresh: forceRefresh,
                )
                .then((metadata) => <DlsiteMetadata>[metadata]);
    }

    return DlsiteMetadataBatchSession(
      entries: entries,
      lookup: (query) => runLookup(query, forceRefresh: false),
      forceRefreshLookup: (query) => runLookup(query, forceRefresh: true),
      apply: (item) async {
        final metadata = item.confirmedMetadata;
        if (metadata == null) return;
        final workId = item.entry.path;
        final work = remoteController.workByUniqueKey('$sourceId::$workId');
        if (work == null) {
          throw StateError('Remote work $workId no longer exists');
        }
        await remoteController.saveWorkDetail(
          work,
          metadata: metadata,
          saveCover: item.saveCover ?? false,
          preserveDuration: true,
        );
      },
    );
  }

  final DlsiteMetadataBatchLookup _lookup;
  final DlsiteMetadataBatchLookup? _forceRefreshLookup;
  final DlsiteMetadataBatchApply? _apply;
  final void Function()? _onApplyCompleted;
  final int maxConcurrentLookups;
  final List<DlsiteMetadataBatchItem> _items;
  final Queue<int> _pending = Queue<int>();
  final Set<int> _queued = <int>{};
  final Set<int> _active = <int>{};
  final Set<int> _forceRefreshIndices = <int>{};
  bool _started = false;
  bool _disposed = false;

  final _statusCounts = List<int>.filled(
    DlsiteMetadataBatchLookupStatus.values.length,
    0,
  );
  final _filteredItems = {
    for (final filter in DlsiteMetadataBatchFilter.values)
      if (filter != DlsiteMetadataBatchFilter.all) filter: SplayTreeSet<int>(),
  };
  final _filteredSnapshots = <DlsiteMetadataBatchFilter, List<int>>{};
  int _confirmedCount = 0;
  int _exactMatchFoundCount = 0;
  int _appliedCount = 0;

  List<DlsiteMetadataBatchItem> get items =>
      List<DlsiteMetadataBatchItem>.unmodifiable(_items);

  int get itemCount => _items.length;
  DlsiteMetadataBatchItem itemAt(int index) => _items[index];

  // The unfiltered view addresses rows directly. Filtered views copy only
  // their matching indices and reuse that projection until membership changes.
  List<int>? filteredIndices(DlsiteMetadataBatchFilter filter) {
    if (filter == DlsiteMetadataBatchFilter.all) return null;
    return _filteredSnapshots.putIfAbsent(
      filter,
      () => List<int>.unmodifiable(_filteredItems[filter]!),
    );
  }

  int _count(DlsiteMetadataBatchLookupStatus status) =>
      _statusCounts[status.index];

  int get confirmedCount => _confirmedCount;
  int get appliedCount => _appliedCount;
  int get completedLookupCount =>
      itemCount - _count(DlsiteMetadataBatchLookupStatus.searching);
  int get exactMatchFoundCount => _exactMatchFoundCount;
  int get failedLookupCount => _count(DlsiteMetadataBatchLookupStatus.failed);
  int get saveFailedCount => _count(DlsiteMetadataBatchLookupStatus.saveFailed);

  bool get hasPendingLookups => completedLookupCount != itemCount;

  bool get hasUnappliedWork =>
      hasPendingLookups ||
      _count(DlsiteMetadataBatchLookupStatus.found) > 0 ||
      _count(DlsiteMetadataBatchLookupStatus.confirmed) > 0 ||
      saveFailedCount > 0;

  void _countItem(DlsiteMetadataBatchItem item, int delta) {
    if (item.status == DlsiteMetadataBatchLookupStatus.applied) {
      _appliedCount += delta;
    }
    if (item.isExcluded) return;
    _statusCounts[item.status.index] += delta;
    if (item.isReadyToApply) _confirmedCount += delta;
    if (item.isSingleExactMatch) _exactMatchFoundCount += delta;
  }

  DlsiteMetadataBatchFilter? _filterFor(DlsiteMetadataBatchItem item) {
    if (item.isExcluded) return null;
    return switch (item.status) {
      DlsiteMetadataBatchLookupStatus.searching => null,
      DlsiteMetadataBatchLookupStatus.found => DlsiteMetadataBatchFilter.review,
      DlsiteMetadataBatchLookupStatus.confirmed ||
      DlsiteMetadataBatchLookupStatus.applied =>
        DlsiteMetadataBatchFilter.confirmed,
      DlsiteMetadataBatchLookupStatus.failed ||
      DlsiteMetadataBatchLookupStatus.saveFailed ||
      DlsiteMetadataBatchLookupStatus.notFound =>
        DlsiteMetadataBatchFilter.failed,
    };
  }

  void _replaceItem(int index, DlsiteMetadataBatchItem next) {
    final previous = _items[index];
    _countItem(previous, -1);
    _items[index] = next;
    _countItem(next, 1);
    final previousFilter = _filterFor(previous);
    final nextFilter = _filterFor(next);
    if (previousFilter == nextFilter) return;
    if (previousFilter != null) {
      _filteredItems[previousFilter]!.remove(index);
      _filteredSnapshots.remove(previousFilter);
    }
    if (nextFilter != null) {
      _filteredItems[nextFilter]!.add(index);
      _filteredSnapshots.remove(nextFilter);
    }
  }

  void start() {
    if (_started) return;
    _started = true;
    for (var index = 0; index < _items.length; index += 1) {
      if (!_items[index].isExcluded &&
          _items[index].status == DlsiteMetadataBatchLookupStatus.searching) {
        _enqueue(index);
      }
    }
    _pump();
  }

  void toggleExcluded(int index) {
    if (index < 0 || index >= _items.length) return;
    final item = _items[index];
    if (item.status == DlsiteMetadataBatchLookupStatus.applied) return;
    final nextExcluded = !item.isExcluded;
    _replaceItem(index, item.copyWith(isExcluded: nextExcluded));
    if (nextExcluded) {
      _pending.remove(index);
      _queued.remove(index);
    } else if (item.status == DlsiteMetadataBatchLookupStatus.searching &&
        !_active.contains(index)) {
      _enqueue(index);
      _pump();
    }
    _notify();
  }

  void retry(int index) {
    if (index < 0 ||
        index >= _items.length ||
        _active.contains(index) ||
        _items[index].isExcluded) {
      return;
    }
    final item = _items[index];
    if (item.status == DlsiteMetadataBatchLookupStatus.applied ||
        !item.query.hasQuery) {
      return;
    }
    _replaceItem(
      index,
      item.copyWith(
        status: DlsiteMetadataBatchLookupStatus.searching,
        candidates: const <DlsiteMetadata>[],
        clearError: true,
      ),
    );
    _forceRefreshIndices.add(index);
    _enqueue(index);
    _notify();
    _pump();
  }

  void retryAllFailed() {
    var enqueued = false;
    for (var index = 0; index < _items.length; index += 1) {
      final item = _items[index];
      if (_active.contains(index) ||
          item.isExcluded ||
          item.status != DlsiteMetadataBatchLookupStatus.failed ||
          !item.query.hasQuery) {
        continue;
      }
      _replaceItem(
        index,
        item.copyWith(
          status: DlsiteMetadataBatchLookupStatus.searching,
          candidates: const <DlsiteMetadata>[],
          clearError: true,
        ),
      );
      _forceRefreshIndices.add(index);
      _enqueue(index);
      enqueued = true;
    }
    if (!enqueued) return;
    _notify();
    _pump();
  }

  int confirmAllMatched({bool saveCover = true}) {
    var confirmed = 0;
    for (var index = 0; index < _items.length; index += 1) {
      final item = _items[index];
      if (!item.isSingleExactMatch) continue;
      final candidate = item.candidates.first;
      _replaceItem(
        index,
        item.copyWith(
          status: DlsiteMetadataBatchLookupStatus.confirmed,
          confirmedMetadata: candidate,
          saveCover:
              saveCover &&
              item.entry.target.isLibraryRootFolder &&
              candidate.coverUrl != null,
          clearError: true,
        ),
      );
      confirmed += 1;
    }
    if (confirmed > 0) _notify();
    return confirmed;
  }

  void confirm(
    int index, {
    required DlsiteMetadata metadata,
    required bool saveCover,
  }) {
    if (index < 0 || index >= _items.length) return;
    final item = _items[index];
    if (item.isExcluded || !item.isReviewable) return;
    _replaceItem(
      index,
      item.copyWith(
        status: DlsiteMetadataBatchLookupStatus.confirmed,
        confirmedMetadata: metadata,
        saveCover: saveCover,
        clearError: true,
      ),
    );
    _notify();
  }

  int? reviewableIndexFrom(int currentIndex, int direction) {
    for (
      var index = currentIndex + direction;
      index >= 0 && index < _items.length;
      index += direction
    ) {
      if (!_items[index].isExcluded && _items[index].isReviewable) {
        return index;
      }
    }
    return null;
  }

  int? nextUnconfirmedFoundIndexFrom(
    int currentIndex, {
    Set<int> skippedIndices = const {},
  }) {
    for (var index = currentIndex + 1; index < _items.length; index += 1) {
      final item = _items[index];
      if (!skippedIndices.contains(index) &&
          !item.isExcluded &&
          item.status == DlsiteMetadataBatchLookupStatus.found) {
        return index;
      }
    }
    for (
      var index = 0;
      index < currentIndex && index < _items.length;
      index += 1
    ) {
      final item = _items[index];
      if (!skippedIndices.contains(index) &&
          !item.isExcluded &&
          item.status == DlsiteMetadataBatchLookupStatus.found) {
        return index;
      }
    }
    return null;
  }

  Future<DlsiteMetadataBatchApplyResult> applyConfirmed() async {
    final apply = _apply;
    if (apply == null) {
      throw StateError('This batch session cannot save metadata.');
    }
    if (hasPendingLookups) {
      throw StateError('Cannot save metadata while lookups are pending.');
    }
    var savedCount = 0;
    var saveFailedCount = 0;
    final skippedCount = _items
        .where(
          (item) =>
              item.isExcluded ||
              item.status == DlsiteMetadataBatchLookupStatus.notFound ||
              item.status == DlsiteMetadataBatchLookupStatus.found,
        )
        .length;
    final lookupFailedCount = failedLookupCount;
    try {
      for (var index = 0; index < _items.length; index += 1) {
        if (_disposed) break;
        final item = _items[index];
        if (!item.isReadyToApply) continue;
        try {
          await apply(item);
          if (_disposed) break;
          _replaceItem(
            index,
            item.copyWith(
              status: DlsiteMetadataBatchLookupStatus.applied,
              clearError: true,
            ),
          );
          savedCount += 1;
        } catch (error) {
          if (_disposed) break;
          _replaceItem(
            index,
            item.copyWith(
              status: DlsiteMetadataBatchLookupStatus.saveFailed,
              error: error,
            ),
          );
          saveFailedCount += 1;
        }
      }
    } finally {
      _onApplyCompleted?.call();
      _notify();
    }
    return DlsiteMetadataBatchApplyResult(
      savedCount: savedCount,
      skippedCount: skippedCount,
      failedCount: lookupFailedCount + saveFailedCount,
      saveFailedCount: saveFailedCount,
    );
  }

  void _enqueue(int index) {
    if (_queued.add(index)) _pending.add(index);
  }

  void _pump() {
    while (!_disposed &&
        _active.length < maxConcurrentLookups &&
        _pending.isNotEmpty) {
      final index = _pending.removeFirst();
      _queued.remove(index);
      _active.add(index);
      unawaited(_runLookup(index));
    }
  }

  Future<void> _runLookup(int index) async {
    final item = _items[index];
    if (item.isExcluded) {
      _active.remove(index);
      _notify();
      _pump();
      return;
    }
    final forceRefresh = _forceRefreshIndices.remove(index);
    try {
      final lookup = forceRefresh ? (_forceRefreshLookup ?? _lookup) : _lookup;
      final candidates = await lookup(item.query);
      if (_disposed) return;
      final currentItem = _items[index];
      _replaceItem(
        index,
        currentItem.copyWith(
          status: candidates.isEmpty
              ? DlsiteMetadataBatchLookupStatus.notFound
              : DlsiteMetadataBatchLookupStatus.found,
          candidates: List<DlsiteMetadata>.unmodifiable(candidates),
          clearError: true,
        ),
      );
    } on DlsiteMetadataException catch (error) {
      if (_disposed) return;
      final currentItem = _items[index];
      _replaceItem(
        index,
        currentItem.copyWith(
          status: error.isNotFound
              ? DlsiteMetadataBatchLookupStatus.notFound
              : DlsiteMetadataBatchLookupStatus.failed,
          candidates: const <DlsiteMetadata>[],
          error: error,
        ),
      );
    } catch (error) {
      if (_disposed) return;
      final currentItem = _items[index];
      _replaceItem(
        index,
        currentItem.copyWith(
          status: DlsiteMetadataBatchLookupStatus.failed,
          candidates: const <DlsiteMetadata>[],
          error: error,
        ),
      );
    } finally {
      _active.remove(index);
      _notify();
      _pump();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
