import 'dart:async';

import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/logging/app_log_service.dart';
import 'cover_artwork_cache_service.dart';
import 'library_entry_editor_service.dart';
import 'library_snapshot_cache_service.dart';
import 'library_persistence_coordinator.dart';
import 'library_service.dart';
import '../domain/library_entry.dart';
import '../domain/library_persistence_repository.dart';
import 'library_scan_models.dart';
import 'library_state_models.dart';

/// Applies catalog writes to the single LibraryService state and its batches.
final class LibraryCatalogWriteCoordinator {
  LibraryCatalogWriteCoordinator({
    required LibraryService service,
    required this.databaseRepository,
    required this.snapshotCacheService,
    required LibraryPersistenceCoordinator persistenceCoordinator,
    required CoverArtworkCacheService? Function() coverArtwork,
    required void Function() syncState,
  }) : _service = service,
       _persistenceCoordinator = persistenceCoordinator,
       _coverArtwork = coverArtwork,
       _syncStateSlice = syncState;
  final LibraryService _service;
  final LibraryPersistenceRepository databaseRepository;
  final LibrarySnapshotCacheService snapshotCacheService;
  final LibraryPersistenceCoordinator _persistenceCoordinator;
  final CoverArtworkCacheService? Function() _coverArtwork;
  final void Function() _syncStateSlice;
  void Function(List<String>)? _trackRemovalHandler;
  _LibraryBatchSnapshot? _batchBefore;
  _StagedRefreshRollback? _stagedRefresh;
  final _removedTrackPaths = LibraryService.createPathSet();
  final _removedEntryPaths = LibraryService.createPathIndex<Set<String>>();
  bool _batchExclusionsChanged = false;
  Future<void>? _batchCommitTail;
  int _batchResetGeneration = 0;
  int _playbackTimeRevision = 0;
  int get playbackTimeRevision => _playbackTimeRevision;

  Future<void> flushPendingBatches() =>
      _batchCommitTail ?? Future<void>.value();

  Future<void> _enqueueBatchFinalize(Future<void> Function() action) {
    final previous = _batchCommitTail;
    final task = (previous ?? Future<void>.value()).then<void>((_) => action());
    final tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _batchCommitTail = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_batchCommitTail, tail)) _batchCommitTail = null;
      }),
    );
    return task;
  }

  Set<String> retainedDiskFolders(
    String root,
    LibraryEntryDiskSnapshot snapshot,
  ) {
    const organizer = LibraryService.organizer;
    final liveFolders = LibraryService.createPathSet();
    final visitedParents = LibraryService.createPathSet();
    void addFolderAndAncestors(String folderPath) {
      var current = organizer.canonicalLibraryFolderPath(root, folderPath);
      while (!PathMatcher.equalsNormalized(current, root) &&
          PathMatcher.isWithinOrEqual(current, root)) {
        if (!liveFolders.add(current)) break;
        final parent = organizer.parentLibraryFolderPath(current, root);
        if (parent == null || PathMatcher.equalsNormalized(parent, current)) {
          break;
        }
        current = parent;
      }
    }

    for (final folder in snapshot.scannedFolderPaths) {
      addFolderAndAncestors(folder);
    }
    final populatedWorks = <String>{};
    void retainWork(String folder) {
      final work = organizer.workScopeFolderPath(root, folder);
      if (work != null) populatedWorks.add(PathMatcher.equivalenceKey(work));
    }

    final hasTrackParents = snapshot.trackParentPaths.isNotEmpty;
    for (final track in snapshot.audioFilePaths) {
      final parent = hasTrackParents
          ? snapshot.trackParentPaths[PathMatcher.normalize(track)] ??
                PathMatcher.parentPath(track)
          : PathMatcher.parentPath(track);
      if (parent == null || !visitedParents.add(parent)) continue;
      addFolderAndAncestors(parent);
      retainWork(parent);
    }
    for (final folder in _service.excludedFoldersForLibrary(root)) {
      retainWork(organizer.canonicalLibraryFolderPath(root, folder));
    }
    // Android file deletion can leave empty directory shells. Keep excluded
    // works restorable, but do not keep active work records with no disk media.
    final retainedFolders = liveFolders.where((folder) {
      final work = organizer.workScopeFolderPath(root, folder);
      return work != null &&
          populatedWorks.contains(PathMatcher.equivalenceKey(work));
    }).toSet();
    return retainedFolders;
  }

  Future<void> reconcileDiskSnapshot(
    String root,
    LibraryEntryDiskSnapshot snapshot,
    Set<String> retainedFolders,
  ) async {
    const organizer = LibraryService.organizer;
    final retainedIndex = PathMembershipIndex(retainedFolders);
    try {
      await beginLibraryBatch(snapshotAllEntries: false);
      rememberBatchEntriesForLibrary(root);
      for (final folder in _service.childFoldersForLibrary(root)) {
        if (PathMatcher.equalsNormalized(folder, root)) continue;
        final canonical = organizer.canonicalLibraryFolderPath(root, folder);
        if (!retainedIndex.containsEquivalent(canonical)) {
          removeWatchedFolder(folder, notify: false);
        }
      }
      removeTracksDeletedFromFolder(root, snapshot.audioFilePathSet);
      removeLibraryEntriesDeletedFromFolder(root, root, {
        ...snapshot.audioFilePaths,
        ...retainedFolders,
      });
      await endLibraryBatch();
    } catch (error, stackTrace) {
      AppLogService.error(
        'library_disk_snapshot_reconcile_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void attachTrackRemovalHandler(void Function(List<String>) handler) {
    _trackRemovalHandler ??= handler;
  }

  void detachRuntimeHandlers() {
    _trackRemovalHandler = null;
  }

  void addWatchedFolder(String folderPath, {bool notify = true}) {
    final changed = _service.addWatchedFolder(
      folderPath,
      onPersist: () => unawaited(_persistenceCoordinator.saveCatalogLists()),
    );
    if (changed && notify) _syncStateSlice();
  }

  void addWatchedLibrary(String folderPath, {bool notify = true}) {
    final changed = _service.addWatchedLibrary(
      folderPath,
      onPersist: () => unawaited(_persistenceCoordinator.saveCatalogLists()),
    );
    if (changed && notify) _syncStateSlice();
  }

  void removeWatchedFolder(String folderPath, {bool notify = true}) {
    final changed = _service.removeWatchedFolder(
      folderPath,
      onPersist: () => unawaited(_persistenceCoordinator.saveCatalogLists()),
    );
    if (changed && notify) _syncStateSlice();
  }

  void removeWatchedLibrary(String folderPath, {bool notify = true}) {
    final changed = _service.removeWatchedLibrary(
      folderPath,
      onPersist: () => unawaited(_persistenceCoordinator.saveCatalogLists()),
    );
    if (changed && notify) _syncStateSlice();
  }

  void recordLibraryEntriesForTracks(
    String libraryPath,
    List<MusicTrack> tracks, {
    Iterable<String> folderPaths = const <String>[],
    bool persist = true,
    LibraryExclusionMatcher? exclusionMatcher,
    LibraryEntrySnapshot? entrySnapshot,
    bool refreshWrite = false,
  }) {
    var entries = _service.buildLibraryEntries(
      libraryPath,
      tracks,
      folderPaths: folderPaths,
      exclusionMatcher: exclusionMatcher,
    );
    if (entrySnapshot != null) {
      entries = entries
          .where(entrySnapshot.entryNeedsRefresh)
          .toList(growable: false);
    }
    if (entries.isEmpty) return;
    _rememberBatchEntries(libraryPath, entries.map((entry) => entry.path));
    _service.replaceLibraryEntries(entries);
    if (refreshWrite) {
      for (final entry in entries) {
        _stagedRefresh!.entryWrites.putIfAbsent(
          PathMatcher.normalize(entry.libraryPath),
          LibraryService.createPathIndex<LibraryEntry>,
        )[PathMatcher.normalize(entry.path)] = _service.libraryEntryForPath(
          entry.libraryPath,
          entry.path,
        )!;
      }
    }
    entrySnapshot?.remember(entries);
    _persistenceCoordinator.queueOrPersistEntries(entries, persist: persist);
  }

  void recordEntriesForTracks(List<MusicTrack> tracks, {bool persist = true}) {
    final entries = <LibraryEntry>[];
    final tracksByLibrary = LibraryService.createPathIndex<List<MusicTrack>>();
    for (final track in tracks) {
      final libraryPath = _service.libraryPathForTrack(track);
      if (libraryPath == null || libraryPath.isEmpty) continue;
      tracksByLibrary.putIfAbsent(libraryPath, () => <MusicTrack>[]).add(track);
    }
    for (final entry in tracksByLibrary.entries) {
      final records = _service.buildLibraryEntries(entry.key, entry.value);
      _rememberBatchEntries(entry.key, records.map((record) => record.path));
      entries.addAll(records);
    }
    if (entries.isEmpty) return;
    _service.replaceLibraryEntries(entries);
    _persistenceCoordinator.queueOrPersistEntries(entries, persist: persist);
  }

  void replaceTrackInIndexes(MusicTrack updated) {
    final previous = _service.libraryByPath[updated.path];
    if (previous?.lastPlayedAt != updated.lastPlayedAt) {
      _playbackTimeRevision++;
    }
    _service.rememberStagedTrack(updated.path, previous);
    _service.libraryByPath[updated.path] = updated;
    final index = _service.libraryIndexByPath[updated.path];
    if (index != null &&
        index < _service.library.length &&
        _service.library[index].path == updated.path) {
      _service.library[index] = updated;
    } else {
      final fallbackIndex = _service.library.indexWhere(
        (item) => item.path == updated.path,
      );
      if (fallbackIndex >= 0) {
        _service.library[fallbackIndex] = updated;
      }
    }
    final groupTracks = _service.tracksByGroup[updated.groupKey];
    if (groupTracks == null) return;
    final groupIndex = groupTracks.indexWhere(
      (item) => item.path == updated.path,
    );
    if (groupIndex < 0) return;
    final nextGroupTracks = List<MusicTrack>.of(groupTracks);
    nextGroupTracks[groupIndex] = updated;
    _service.tracksByGroup[updated.groupKey] = List<MusicTrack>.unmodifiable(
      nextGroupTracks,
    );
  }

  Future<void> persistRetargetedManualCovers(
    List<({MusicTrack original, String savedPath})> tracks,
  ) async {
    final updated = <MusicTrack>[
      for (final selection in tracks)
        if (_service.libraryByPath[selection.original.path] case final current?)
          if (current.manualCoverPath == selection.original.manualCoverPath)
            current.copyWith(manualCoverPath: selection.savedPath),
    ];
    addOrReplaceTracks(
      updated,
      mergeExistingState: false,
      persist: false,
      recordEntries: false,
    );
    if (_persistenceCoordinator.enabled) {
      await databaseRepository.updateTrackManualCoverPaths({
        for (final track in updated) track.path: track.manualCoverPath!,
      });
    }
  }

  void updateMissingDuration(
    String trackPath,
    Duration duration, {
    required void Function(MusicTrack) onPersisted,
  }) {
    final current = _service.libraryByPath[trackPath];
    if (current == null ||
        current.duration > Duration.zero ||
        duration <= Duration.zero) {
      return;
    }
    final updated = current.copyWith(duration: duration);
    replaceTrackInIndexes(updated);
    if (_persistenceCoordinator.enabled) {
      unawaited(
        databaseRepository
            .updateTrackDurations({current.path: duration})
            .then((_) => onPersisted(updated)),
      );
    }
  }

  void addTracks(List<MusicTrack> tracks, {bool persist = true}) {
    if (tracks.isEmpty) return;
    final mutation = _service.addTracks(tracks, persist: persist);
    if (mutation.tracks.isEmpty) return;
    recordEntriesForTracks(mutation.tracks, persist: persist);
    if (mutation.batched) return;
    _coverArtwork()?.invalidateCatalogTracks(mutation.tracks);
    _markLibraryStructureChanged();
    if (persist && _persistenceCoordinator.enabled) {
      unawaited(databaseRepository.upsertCatalogTracks(mutation.tracks));
      if (mutation.didChangeGroupOrder) {
        unawaited(_persistenceCoordinator.saveCatalogLists());
      }
    }
  }

  void addOrReplaceTracks(
    List<MusicTrack> tracks, {
    bool persist = true,
    bool mergeExistingState = true,
    bool recordEntries = true,
  }) {
    if (tracks.isEmpty) return;
    final mutation = _service.addOrReplaceTracks(
      tracks,
      persist: persist,
      mergeExistingState: mergeExistingState,
    );
    if (mutation.tracks.isEmpty) return;
    if (recordEntries) {
      recordEntriesForTracks(mutation.tracks, persist: persist);
    }
    if (mutation.batched) return;
    _coverArtwork()?.invalidateCatalogTracks(mutation.tracks);
    _markLibraryStructureChanged();
    if (persist && _persistenceCoordinator.enabled) {
      unawaited(databaseRepository.upsertCatalogTracks(mutation.tracks));
      if (mutation.didChangeGroupOrder || mutation.didReplaceGroup) {
        unawaited(_persistenceCoordinator.saveCatalogLists());
      }
    }
  }

  void _markLibraryStructureChanged() {
    snapshotCacheService.markStructureChanged();
    _syncStateSlice();
  }

  void syncGroupOrderAfterRemoval() {
    // Batch commits publish the rebuilt group buckets after persisting rows.
    if (_batchCommitTail != null || _service.libraryBatchDepth > 0) {
      _service.syncGroupOrderFromLibrary();
    } else {
      _service.syncGroupOrderFromTrackedGroups();
    }
  }

  List<String> removeTracksMatching(
    bool Function(MusicTrack track) test, {
    bool persist = true,
  }) {
    return _publishRemoval(_service.removeTracksWhere(test), persist);
  }

  List<String> _publishRemoval(
    ({List<MusicTrack> tracks, bool batched}) mutation,
    bool persist,
  ) {
    final removedPaths = mutation.tracks
        .map((track) => track.path)
        .toList(growable: false);
    if (removedPaths.isEmpty) return const <String>[];
    if (!mutation.batched) {
      _coverArtwork()?.invalidateCatalogTracks(mutation.tracks);
    }
    if (!mutation.batched) _trackRemovalHandler?.call(removedPaths);
    if (persist && _persistenceCoordinator.enabled) {
      if (mutation.batched) {
        _removedTrackPaths.addAll(removedPaths);
      } else {
        unawaited(databaseRepository.deleteTracks(removedPaths));
      }
    }
    if (!mutation.batched) {
      _markLibraryStructureChanged();
    }
    return removedPaths;
  }

  List<String> removeTracksByPath(
    Iterable<String> trackPaths, {
    bool persist = true,
  }) {
    final paths = LibraryService.createPathSet(trackPaths);
    if (paths.isEmpty) return const [];
    if (paths.length == 1) {
      return _publishRemoval(_service.removeTrackByPath(paths.single), persist);
    }
    return removeTracksMatching(
      (track) => paths.contains(track.path),
      persist: persist,
    );
  }

  void removeTracksDeletedFromFolder(
    String folderPath,
    Set<String> scannedPaths,
  ) {
    final normalizedFolder = PathMatcher.normalize(folderPath);
    final scannedPathIndex = PathMembershipIndex(scannedPaths);
    removeTracksMatching((track) {
      if (!LibraryService.organizer.trackBelongsToLibrary(
        normalizedFolder,
        track,
      )) {
        return false;
      }
      return !scannedPathIndex.containsEquivalent(track.path);
    });
  }

  void removeLibraryEntriesDeletedFromFolder(
    String libraryPath,
    String folderPath,
    Set<String> retainedPaths,
  ) {
    final removedPaths = _service.removeLibraryEntriesMissingFromFolderScan(
      libraryPath,
      folderPath,
      retainedPaths,
      onRemoved: (entry) => _rememberRemovedBatchEntry(libraryPath, entry),
    );
    if (removedPaths.isNotEmpty && _persistenceCoordinator.enabled) {
      _persistRemovedEntries(libraryPath, removedPaths);
    }
  }

  void removeLibraryEntriesByPaths(
    String libraryPath,
    Iterable<String> entryPaths,
  ) {
    _rememberBatchEntries(libraryPath, entryPaths);
    final removedPaths = _service.removeLibraryEntriesByPaths(
      libraryPath,
      entryPaths,
    );
    if (removedPaths.isNotEmpty && _persistenceCoordinator.enabled) {
      _persistRemovedEntries(libraryPath, removedPaths);
    }
  }

  void _persistRemovedEntries(String libraryPath, List<String> removedPaths) {
    if (_service.libraryBatchDepth > 0) {
      _removedEntryPaths
          .putIfAbsent(libraryPath, LibraryService.createPathSet)
          .addAll(removedPaths);
    } else {
      unawaited(
        _persistenceCoordinator.commitLibraryBatch(
          tracks: const [],
          entries: const [],
          removedTrackPaths: removedPaths
              .where((path) => _service.trackByPath(path) == null)
              .toList(),
          removedEntryPaths: {libraryPath: removedPaths},
        ),
      );
    }
  }

  Future<void> beginLibraryBatch({bool snapshotAllEntries = true}) async {
    // A new catalog snapshot must observe the preceding commit or rollback.
    var pending = _batchCommitTail;
    while (pending != null) {
      await pending;
      pending = _batchCommitTail;
    }
    if (_service.libraryBatchDepth == 0) {
      _batchBefore = _LibraryBatchSnapshot(
        _service,
        snapshotAllEntries: snapshotAllEntries,
      );
      _service.libraryDerivedGeneration++;
      _service.catalogWriteGeneration++;
    } else if (snapshotAllEntries &&
        _batchBefore?.snapshotAllEntries == false) {
      _batchBefore!.captureAllEntries(_service);
    }
    _service.libraryBatchDepth++;
  }

  void rememberBatchEntriesForLibrary(String libraryPath) {
    final snapshot = _batchBefore;
    if (snapshot == null || snapshot.snapshotAllEntries) return;
    final normalizedLibraryPath = PathMatcher.normalize(libraryPath);
    final existing = _service.libraryEntriesByLibrary[normalizedLibraryPath];
    if (existing == null || existing.isEmpty) return;
    final before = snapshot.entries.putIfAbsent(
      normalizedLibraryPath,
      LibraryService.createPathIndex<LibraryEntry?>,
    );
    for (final entry in existing.entries) {
      before.putIfAbsent(entry.key, () => entry.value);
    }
  }

  void _rememberRemovedBatchEntry(String libraryPath, LibraryEntry entry) {
    final snapshot = _batchBefore;
    if (snapshot == null || snapshot.snapshotAllEntries) return;
    final before = snapshot.entries.putIfAbsent(
      libraryPath,
      LibraryService.createPathIndex<LibraryEntry?>,
    );
    before.putIfAbsent(entry.path, () => entry);
  }

  void _rememberBatchEntries(String libraryPath, Iterable<String> paths) {
    final snapshot = _batchBefore;
    if (snapshot == null || snapshot.snapshotAllEntries) return;
    final before = snapshot.entries.putIfAbsent(
      libraryPath,
      LibraryService.createPathIndex<LibraryEntry?>,
    );
    for (final path in paths) {
      before.putIfAbsent(
        path,
        () => _service.libraryEntryForPath(libraryPath, path),
      );
    }
  }

  void queueBatchExclusions(List<LibraryEntry> entries) {
    _persistenceCoordinator.queueOrPersistEntries(entries, persist: true);
    _batchExclusionsChanged = true;
  }

  Future<void> beginStagedLibraryRefresh() async {
    await beginLibraryBatch(snapshotAllEntries: false);
    _stagedRefresh = _StagedRefreshRollback();
    _service.stagedOriginalTracks =
        LibraryService.createPathIndex<MusicTrack?>();
  }

  int applyStagedLibraryRefreshChunk({
    required String sourceFolderPath,
    required String libraryRoot,
    List<MusicTrack> tracks = const <MusicTrack>[],
    List<MusicTrack> entryTracks = const <MusicTrack>[],
    LibraryExclusionMatcher? exclusionMatcher,
    LibraryEntrySnapshot? entrySnapshot,
    Iterable<String> folderPaths = const <String>[],
    Iterable<String> removeWatchedFolders = const <String>[],
    Iterable<String> addWatchedFolders = const <String>[],
    Iterable<String> removeTrackPaths = const <String>[],
    Iterable<String> removeEntryPaths = const <String>[],
    bool persist = true,
  }) {
    final rollback = _stagedRefresh!;
    // Isolate results may predate an exclusion or its undo.
    final currentExclusions = _service.libraryExclusionMatcherForLibrary(
      libraryRoot,
    );
    final activeTracksMap = LibraryService.createPathIndex<MusicTrack>();
    for (final track in tracks) {
      if (!currentExclusions.isTrackPathExcluded(
        track.path,
        parentPath: track.groupKey,
      )) {
        activeTracksMap[track.path] = track;
      }
    }
    for (final track in entryTracks) {
      if (!currentExclusions.isTrackPathExcluded(
            track.path,
            parentPath: track.groupKey,
          ) &&
          !_service.libraryByPath.containsKey(track.path)) {
        activeTracksMap[track.path] = track;
      }
    }
    final activeTracks = activeTracksMap.values.toList(growable: false);
    for (final folderPath in removeWatchedFolders) {
      removeWatchedFolder(folderPath, notify: false);
      rollback.folderWrites[PathMatcher.normalize(folderPath)] = false;
    }
    final tracksForEntries = entrySnapshot != null
        ? entryTracks
        : (entryTracks.isEmpty ? tracks : entryTracks);
    if (tracksForEntries.isNotEmpty || folderPaths.isNotEmpty) {
      recordLibraryEntriesForTracks(
        libraryRoot,
        tracksForEntries,
        folderPaths: folderPaths,
        persist: persist,
        exclusionMatcher: currentExclusions,
        entrySnapshot: entrySnapshot,
        refreshWrite: true,
      );
    }
    for (final folderPath in addWatchedFolders) {
      if (currentExclusions.isExcluded(folderPath)) continue;
      addWatchedFolder(folderPath, notify: false);
      rollback.folderWrites[PathMatcher.normalize(folderPath)] = true;
    }
    final beforeCount = _service.library.length;
    if (activeTracks.isNotEmpty) {
      addOrReplaceTracks(activeTracks, persist: persist, recordEntries: false);
      for (final track in activeTracks) {
        final current = _service.libraryByPath[track.path];
        if (current != null) rollback.trackWrites[current.path] = current;
      }
    }
    final tracksToRemove = removeTrackPaths.toList(growable: false);
    for (final trackPath in tracksToRemove) {
      final current = _service.libraryByPath[trackPath];
      if (current != null) rollback.removedTracks[trackPath] = current;
    }
    if (tracksToRemove.isNotEmpty) removeTracksByPath(tracksToRemove);
    final entriesToRemove = removeEntryPaths.toList(growable: false);
    if (entriesToRemove.isNotEmpty) {
      for (final entryPath in entriesToRemove) {
        final current = _service.libraryEntryForPath(libraryRoot, entryPath);
        if (current == null) continue;
        rollback.removedEntries.putIfAbsent(
          PathMatcher.normalize(libraryRoot),
          LibraryService.createPathIndex<LibraryEntry>,
        )[PathMatcher.normalize(entryPath)] = current;
      }
      removeLibraryEntriesByPaths(libraryRoot, entriesToRemove);
    }
    return _service.library.length - beforeCount;
  }

  Future<void> finishStagedLibraryRefresh({bool commit = true}) {
    if (commit) return endLibraryBatch();
    final before = _batchBefore;
    if (before == null) return Future<void>.value();
    _batchBefore = null;
    final changed = _service.libraryBatchChanged;
    final affected = changed
        ? _diffStagedTracks().affected
        : const <MusicTrack>[];
    final rollback = _stagedRefresh!;
    final resetGeneration = _batchResetGeneration;
    _rollbackRefreshWrites(before, rollback);
    _service.libraryBatchDepth = 0;
    _clearBatch();
    if (!changed) return Future<void>.value();
    return _enqueueBatchFinalize(() async {
      if (resetGeneration != _batchResetGeneration) return;
      await rebuildDerivedSnapshot();
      if (resetGeneration != _batchResetGeneration) return;
      _coverArtwork()?.invalidateCatalogTracks(affected);
    });
  }

  void _rollbackRefreshWrites(
    _LibraryBatchSnapshot before,
    _StagedRefreshRollback rollback,
  ) {
    final originalTracks = LibraryService.createPathIndex<MusicTrack>({
      for (final track in before.tracks) track.path: track,
    });
    final tracks = <MusicTrack>[];
    for (final current in _service.library) {
      final scanned = rollback.trackWrites[current.path];
      if (scanned == null) {
        tracks.add(current);
        continue;
      }
      final original = originalTracks[current.path];
      if (original == null) {
        if (!identical(current, scanned)) tracks.add(current);
        continue;
      }
      tracks.add(_restoreRefreshTrack(current, scanned, original));
    }
    for (final entry in rollback.removedTracks.entries) {
      final original = originalTracks[entry.key];
      if (original == null || _service.libraryByPath.containsKey(entry.key)) {
        continue;
      }
      tracks.add(
        _restoreRefreshTrack(
          entry.value,
          rollback.trackWrites[entry.key] ?? entry.value,
          original,
        ),
      );
    }
    _service.library = tracks;
    _service.rebuildLibraryIndexes();
    _service.syncGroupOrderFromLibrary();
    for (final root in rollback.entryWrites.entries) {
      final currentEntries = _service.libraryEntriesByLibrary[root.key];
      if (currentEntries == null) continue;
      for (final entry in root.value.entries) {
        if (!identical(currentEntries[entry.key], entry.value)) continue;
        final original = before.entries[root.key]?[entry.key];
        if (original == null) {
          currentEntries.remove(entry.key);
        } else {
          currentEntries[entry.key] = original.copyWith(
            state: _service.isLibraryPathExcluded(root.key, entry.key)
                ? LibraryEntryState.excluded
                : LibraryEntryState.active,
          );
        }
      }
    }
    for (final root in rollback.removedEntries.entries) {
      final current = _service.libraryEntriesByLibrary[root.key];
      if (current == null) continue;
      for (final entry in root.value.entries) {
        final original = before.entries[root.key]?[entry.key];
        if (original != null && !current.containsKey(entry.key)) {
          current[entry.key] = original.copyWith(
            state: _service.isLibraryPathExcluded(root.key, entry.key)
                ? LibraryEntryState.excluded
                : LibraryEntryState.active,
          );
        }
      }
    }
    for (final entry in rollback.folderWrites.entries) {
      final present = _service.watchedFolders.any(
        (folder) => PathMatcher.equalsNormalized(folder, entry.key),
      );
      if (present != entry.value) continue;
      final wasPresent = before.folders.any(
        (folder) => PathMatcher.equalsNormalized(folder, entry.key),
      );
      if (wasPresent) {
        _service.addWatchedFolder(entry.key);
      } else {
        _service.removeWatchedFolder(entry.key);
      }
    }
  }

  // Native snapshots and authored edits can arrive between scan chunks.
  // Only restore catalog fields still equal to this scan's last write.
  MusicTrack _restoreRefreshTrack(
    MusicTrack current,
    MusicTrack scanned,
    MusicTrack original,
  ) => MusicTrack(
    path: current.path,
    displayName: current.displayName == scanned.displayName
        ? original.displayName
        : current.displayName,
    groupKey: current.groupKey == scanned.groupKey
        ? original.groupKey
        : current.groupKey,
    groupTitle: current.groupTitle == scanned.groupTitle
        ? original.groupTitle
        : current.groupTitle,
    groupSubtitle: current.groupSubtitle == scanned.groupSubtitle
        ? original.groupSubtitle
        : current.groupSubtitle,
    isSingle: current.isSingle == scanned.isSingle
        ? original.isSingle
        : current.isSingle,
    isVideo: current.isVideo == scanned.isVideo
        ? original.isVideo
        : current.isVideo,
    scannedAt: current.scannedAt == scanned.scannedAt
        ? original.scannedAt
        : current.scannedAt,
    fileSizeBytes: current.fileSizeBytes == scanned.fileSizeBytes
        ? original.fileSizeBytes
        : current.fileSizeBytes,
    modifiedAt: current.modifiedAt == scanned.modifiedAt
        ? original.modifiedAt
        : current.modifiedAt,
    duration: current.duration,
    lastPlayedPosition: current.lastPlayedPosition,
    lastPlayedAt: current.lastPlayedAt,
    isFavorite: current.isFavorite,
    tags: current.tags,
    coverCachePath: current.coverCachePath,
    lyricsPath: current.lyricsPath,
    manualCoverPath: current.manualCoverPath,
    remoteCoverUrl: current.remoteCoverUrl,
    remoteMetadataKind: current.remoteMetadataKind,
    remoteMetadata: current.remoteMetadata,
  );

  Future<void> endLibraryBatch() {
    if (_service.libraryBatchDepth <= 0) return Future<void>.value();
    _service.libraryBatchDepth--;
    if (_service.libraryBatchDepth > 0) return Future<void>.value();
    final before = _batchBefore!;
    _batchBefore = null;
    final didChangeLibrary = _service.libraryBatchChanged;
    final refreshRollback = _stagedRefresh;
    final saveExclusions = _batchExclusionsChanged;
    final entriesToPersist = _service.libraryBatchPersistEntriesByKey.values
        .map(
          (entry) =>
              _service.libraryEntryForPath(entry.libraryPath, entry.path),
        )
        .whereType<LibraryEntry>()
        .toList(growable: false);
    final tracksToPersist = LibraryService.createPathIndex<MusicTrack>({
      for (final track in _service.libraryBatchPersistTracks)
        if (_service.libraryByPath.containsKey(track.path))
          track.path: _service.libraryByPath[track.path]!,
    }).values.toList(growable: false);
    final removedEntries = <String, List<String>>{
      for (final entry in _removedEntryPaths.entries)
        entry.key: <String>[
          for (final path in entry.value)
            if (before.entries[entry.key]?[path] != null &&
                _service.libraryEntryForPath(entry.key, path) == null)
              path,
        ],
    };
    final candidateRemovedTracks = LibraryService.createPathSet({
      ..._removedTrackPaths,
      ...removedEntries.values.expand((paths) => paths),
    });
    final diff = didChangeLibrary || candidateRemovedTracks.isNotEmpty
        ? (refreshRollback == null
              ? _diffBatchTracks(before)
              : _diffStagedTracks())
        : null;
    final removedFromBefore = candidateRemovedTracks.isEmpty
        ? const <String>{}
        : LibraryService.createPathSet(diff!.removedPaths);
    final removedTracks = <String>[
      for (final path in candidateRemovedTracks)
        if ((removedFromBefore.contains(path) ||
                before.entries.values.any(
                  (entries) => entries[path]?.isTrack == true,
                )) &&
            !_service.libraryByPath.containsKey(path))
          path,
    ];
    if (didChangeLibrary) {
      _service.syncGroupOrderFromLibrary(
        originalTracks: _service.stagedOriginalTracks,
      );
    }
    final shouldCommit =
        _persistenceCoordinator.enabled &&
        (didChangeLibrary ||
            entriesToPersist.isNotEmpty ||
            removedTracks.isNotEmpty ||
            removedEntries.isNotEmpty);
    final resetGeneration = _batchResetGeneration;
    final writeGeneration = _service.catalogWriteGeneration;
    _clearBatch();
    final commitFuture = shouldCommit
        ? _persistenceCoordinator.commitLibraryBatch(
            tracks: tracksToPersist,
            entries: entriesToPersist,
            removedTrackPaths: removedTracks,
            removedEntryPaths: removedEntries,
          )
        : null;
    commitFuture?.ignore();
    return _enqueueBatchFinalize(() async {
      try {
        if (commitFuture != null) {
          await commitFuture;
        }
      } catch (_) {
        if (resetGeneration != _batchResetGeneration ||
            _service.libraryBatchDepth > 0 ||
            writeGeneration != _service.catalogWriteGeneration) {
          rethrow;
        }
        final affected = diff?.affected ?? _affectedTracks(before);
        if (refreshRollback != null) {
          _rollbackRefreshWrites(before, refreshRollback);
        } else {
          before.restore(_service);
        }
        await rebuildDerivedSnapshot();
        _coverArtwork()?.invalidateCatalogTracks(affected);
        rethrow;
      }
      if (resetGeneration != _batchResetGeneration) return;
      if (saveExclusions) await _persistenceCoordinator.saveExclusions();
      if (resetGeneration != _batchResetGeneration) return;
      if (didChangeLibrary) {
        final batchDiff = diff!;
        await rebuildDerivedSnapshot();
        if (resetGeneration != _batchResetGeneration) return;
        _coverArtwork()?.invalidateCatalogTracks(batchDiff.affected);
        if (batchDiff.removedPaths.isNotEmpty) {
          _trackRemovalHandler?.call(batchDiff.removedPaths);
        }
      }
    });
  }

  List<MusicTrack> _affectedTracks(_LibraryBatchSnapshot before) =>
      _diffBatchTracks(before).affected;

  ({List<MusicTrack> affected, List<String> removedPaths}) _diffStagedTracks() {
    final affected = <MusicTrack>[];
    final removedPaths = <String>[];
    for (final entry in _service.stagedOriginalTracks!.entries) {
      final previous = entry.value;
      final current = _service.libraryByPath[entry.key];
      if (identical(previous, current)) continue;
      if (current != null) affected.add(current);
      if (previous != null) {
        affected.add(previous);
        if (current == null) removedPaths.add(previous.path);
      }
    }
    return (affected: affected, removedPaths: removedPaths);
  }

  ({List<MusicTrack> affected, List<String> removedPaths}) _diffBatchTracks(
    _LibraryBatchSnapshot before,
  ) {
    final beforeTracks = before.tracks;
    final currentTracks = _service.library;
    final affected = <MusicTrack>[];
    final removedPaths = <String>[];
    var bi = 0;
    var ci = 0;
    var fellBack = false;
    while (bi < beforeTracks.length && ci < currentTracks.length) {
      final original = beforeTracks[bi];
      final current = currentTracks[ci];
      if (identical(original, current)) {
        bi++;
        ci++;
        continue;
      }
      if (original.path == current.path) {
        affected.add(current);
        affected.add(original);
        bi++;
        ci++;
        continue;
      }
      if (!_service.libraryByPath.containsKey(original.path)) {
        affected.add(original);
        removedPaths.add(original.path);
        bi++;
        continue;
      }
      fellBack = true;
      break;
    }
    if (!fellBack) {
      for (; bi < beforeTracks.length; bi++) {
        final original = beforeTracks[bi];
        if (!_service.libraryByPath.containsKey(original.path)) {
          affected.add(original);
          removedPaths.add(original.path);
        } else {
          fellBack = true;
          break;
        }
      }
    }
    if (!fellBack) {
      for (; ci < currentTracks.length; ci++) {
        affected.add(currentTracks[ci]);
      }
      return (affected: affected, removedPaths: removedPaths);
    }
    final previous = LibraryService.createPathIndex<MusicTrack>({
      for (var index = bi; index < beforeTracks.length; index++)
        beforeTracks[index].path: beforeTracks[index],
    });
    for (var index = ci; index < currentTracks.length; index++) {
      final track = currentTracks[index];
      final original = previous.remove(track.path);
      if (identical(original, track)) continue;
      affected.add(track);
      if (original != null) affected.add(original);
    }
    for (final remaining in previous.values) {
      affected.add(remaining);
      if (!_service.libraryByPath.containsKey(remaining.path)) {
        removedPaths.add(remaining.path);
      }
    }
    return (affected: affected, removedPaths: removedPaths);
  }

  void resetPersistedState() {
    _batchResetGeneration++;
    _service.catalogWriteGeneration++;
    _batchBefore = null;
    _service.libraryBatchDepth = 0;
    _clearBatch();
    _service
      ..library.clear()
      ..libraryByPath.clear()
      ..libraryIndexByPath.clear()
      ..tracksByGroup.clear()
      ..groupOrder.clear()
      ..groupOrderSet.clear()
      ..replaceWatchedFolders(const [])
      ..watchedLibraries.clear()
      ..excludedLibraryFolders.clear()
      ..excludedLibraryTracks.clear()
      ..invalidateExclusionMatchers()
      ..libraryEntriesByLibrary.clear()
      ..isScanning = false
      ..isBackgroundScanning = false
      ..scanCurrentFolder = ''
      ..scanStage = FolderScanStage.idle
      ..scanFoundCount = 0
      ..scanDuplicateCount = 0
      ..scanFailureCount = 0
      ..markStructureChanged();
  }

  void _clearBatch() {
    _service
      ..libraryBatchChanged = false
      ..stagedOriginalTracks = null
      ..libraryBatchPersistTracks.clear()
      ..libraryBatchPersistEntriesByKey.clear();
    _removedTrackPaths.clear();
    _removedEntryPaths.clear();
    _stagedRefresh = null;
    _batchExclusionsChanged = false;
  }

  Future<bool> rebuildDerivedSnapshot() async {
    final derivedGeneration = ++_service.libraryDerivedGeneration;
    final snapshot = await snapshotCacheService.buildDerivedSnapshot();
    if (derivedGeneration != _service.libraryDerivedGeneration) return false;
    applyDerivedSnapshot(snapshot);
    return true;
  }

  void applyDerivedSnapshot(LibraryDerivedSnapshot snapshot) {
    AppLogService.measureSync(
      'library_derived_snapshot_commit',
      () {
        _service
          ..library = List<MusicTrack>.of(snapshot.library)
          ..libraryByPath = snapshot.libraryByPath
          ..libraryIndexByPath = snapshot.libraryIndexByPath
          ..tracksByGroup = Map<String, List<MusicTrack>>.of(
            snapshot.tracksByGroup,
          )
          ..markStructureChanged(catalogMutation: false);
        snapshotCacheService
          ..markStructureChanged()
          ..adoptCardSnapshot(snapshot.cardSnapshot);
        _syncStateSlice();
      },
      details: {'tracks': snapshot.library.length},
    );
  }
}

/// A single batch's original catalog, used only for failure rollback.
final class _LibraryBatchSnapshot {
  _LibraryBatchSnapshot(
    LibraryService service, {
    required this.snapshotAllEntries,
  }) : tracks = List<MusicTrack>.of(service.library),
       folders = service.watchedFoldersSnapshot,
       libraries = List<String>.of(service.watchedLibraries),
       order = List<String>.of(service.groupOrder),
       entries = LibraryService.createPathIndex<Map<String, LibraryEntry?>>({
         if (snapshotAllEntries)
           for (final entry in service.libraryEntriesByLibrary.entries)
             entry.key: LibraryService.createPathIndex<LibraryEntry?>(
               entry.value,
             ),
       });

  final List<MusicTrack> tracks;
  final List<String> folders;
  final List<String> libraries;
  final List<String> order;
  bool snapshotAllEntries;
  final Map<String, Map<String, LibraryEntry?>> entries;

  void captureAllEntries(LibraryService service) {
    if (snapshotAllEntries) return;
    snapshotAllEntries = true;
    for (final root in service.libraryEntriesByLibrary.entries) {
      final before = entries.putIfAbsent(
        root.key,
        LibraryService.createPathIndex<LibraryEntry?>,
      );
      for (final entry in root.value.entries) {
        // Keep pre-batch state already recorded for earlier mutations in this batch.
        before.putIfAbsent(entry.key, () => entry.value);
      }
    }
  }

  void restore(LibraryService service) {
    service.library = List<MusicTrack>.of(tracks);
    service.libraryByPath = LibraryService.createPathIndex({
      for (final track in tracks) track.path: track,
    });
    service.libraryIndexByPath = LibraryService.createPathIndex({
      for (var index = 0; index < tracks.length; index++)
        tracks[index].path: index,
    });
    service.replaceWatchedFolders(folders);
    service.watchedLibraries
      ..clear()
      ..addAll(libraries);
    service.groupOrder
      ..clear()
      ..addAll(order);
    service.groupOrderSet
      ..clear()
      ..addAll(order);
    if (snapshotAllEntries) service.libraryEntriesByLibrary.clear();
    for (final root in entries.entries) {
      final current = service.libraryEntriesByLibrary.putIfAbsent(
        root.key,
        LibraryService.createPathIndex<LibraryEntry>,
      );
      for (final entry in root.value.entries) {
        final original = entry.value;
        if (original == null) {
          current.remove(entry.key);
        } else {
          current[entry.key] = original;
        }
      }
      if (current.isEmpty) {
        service.libraryEntriesByLibrary.remove(root.key);
      }
    }
  }
}

final class _StagedRefreshRollback {
  final trackWrites = LibraryService.createPathIndex<MusicTrack>();
  final entryWrites =
      LibraryService.createPathIndex<Map<String, LibraryEntry>>();
  final removedTracks = LibraryService.createPathIndex<MusicTrack>();
  final removedEntries =
      LibraryService.createPathIndex<Map<String, LibraryEntry>>();
  final folderWrites = LibraryService.createPathIndex<bool>();
}
