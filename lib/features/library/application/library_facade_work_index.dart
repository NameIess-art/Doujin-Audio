import 'dart:async';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../domain/audio_library_category.dart';
import '../domain/library_node.dart';
import '../domain/library_persistence_repository.dart';
import '../domain/library_work_index.dart';
import '../domain/library_work_index_store.dart';
import 'audio_detail_cache_service.dart';
import 'audio_detail_repository.dart';
import 'cover_artwork_cache_service.dart';
import 'library_prepared_projection.dart';
import 'library_service.dart';
import 'library_work_index_coordinator.dart';
import 'library_work_preparation_service.dart';
import 'work_text_service.dart';

final class LibraryPreparedWorks {
  LibraryPreparedWorks({
    required LibraryWorkIndexStore? store,
    required LibraryService service,
    required bool Function() persistenceEnabled,
    required this.detailCacheService,
    required this.resolveDetail,
    required this.databaseRepository,
    required this.loadCards,
    required this.waitForWrites,
    required CoverArtworkCacheService? Function() coverArtwork,
    required FileCachePlatformGateway fileCacheGateway,
    required bool Function() pathMutationPending,
    required this.progress,
  }) : _workIndexStore = store,
       _service = service,
       _persistenceEnabled = persistenceEnabled,
       _coverArtwork = coverArtwork,
       _fileCacheGateway = fileCacheGateway,
       _pathMutationPending = pathMutationPending;

  final LibraryWorkIndexStore? _workIndexStore;
  final LibraryService _service;
  final bool Function() _persistenceEnabled;
  final AudioDetailCacheService detailCacheService;
  final AudioDetail? Function(AudioDetailTarget) resolveDetail;
  final LibraryPersistenceRepository databaseRepository;
  final Future<List<LibraryNode>> Function() loadCards;
  final Future<void> Function() waitForWrites;
  final CoverArtworkCacheService? Function() _coverArtwork;
  final FileCachePlatformGateway _fileCacheGateway;
  final bool Function() _pathMutationPending;
  final void Function(String, int, int) progress;
  bool _disposed = false;
  int _preparations = 0;
  bool get _preparingWorks => _preparations > 0;
  LibraryWorkIndexCoordinator? _workIndex;
  StreamSubscription<AudioDetailCacheChange>? _workDetailSubscription;
  WorkTextService? _preparationTexts;
  int _observedWorkStructure = -1;
  final _preparedChanges = StreamController<int>.broadcast();
  final _preparedContentChanges = StreamController<int>.broadcast();
  final _recordListeners =
      <String, Set<MultiStreamController<LibraryWorkRecord?>>>{};
  final _recordCallbacks = <String, Set<_PreparedWorkSubscription>>{};
  StreamSubscription<int>? _workIndexSubscription;
  StreamSubscription<int>? _workIndexContentSubscription;
  int _preparedNodeRevision = -1;
  final Map<AudioDetailTarget, (LibraryWorkRecord, LibraryNode)>
  _preparedNodesByTarget = {};
  List<LibraryNode> _preparedNodes = const [];
  Future<List<LibraryNode>>? _preparedTree;
  int _preparedTreeRevision = -1;
  AudioLibraryCategorySnapshot? _preparedCategory;
  (int, int, int)? _preparedCategoryRevision;
  Set<String>? _preparedCategoryPendingDetails;

  bool get supportsPreparedWorkIndex =>
      _workIndexStore != null &&
      _persistenceEnabled() &&
      _coverArtwork() != null;
  bool get hasPreparedWorkIndex =>
      _workIndex?.initialized == true && _workIndex!.usable;
  int get preparedWorkContentRevision => _workIndex?.contentRevision ?? 0;
  int get preparedWorkNodeRevision => _workIndex?.nodeRevision ?? 0;
  int get preparedWorkCount => _workIndex?.count ?? 0;
  int preparedWorkOrderingRevision(LibrarySortCriterion criterion) =>
      _workIndex?.orderingRevision(criterion) ?? 0;
  Object? get preparedWorkError => _workIndex?.error;
  Stream<int> get preparedWorkChanges => _preparedChanges.stream;
  Stream<int> get preparedWorkContentChanges => _preparedContentChanges.stream;
  List<LibraryWorkRecord> get preparedWorkHeaders =>
      _workIndex?.headers ?? const [];

  LibraryWorkRecord? resolvedPreparedWork(AudioDetailTarget target) =>
      hasPreparedWorkIndex ? _workIndex?.resolved(target) : null;

  Stream<LibraryWorkRecord?> watchPreparedWork(AudioDetailTarget target) =>
      Stream.multi((events) {
        if (_disposed) {
          events.closeSync();
          return;
        }
        final key = AudioLibraryDetailKey.forTarget(target);
        final listeners = _recordListeners.putIfAbsent(key, () => {});
        listeners.add(events);
        events.onCancel = () {
          listeners.remove(events);
          if (listeners.isEmpty) _recordListeners.remove(key);
        };
        events.addSync(resolvedPreparedWork(target));
      });

  void Function() listenPreparedWork(
    AudioDetailTarget target,
    void Function(LibraryWorkRecord?) onChanged,
  ) {
    if (_disposed) return () {};
    final key = AudioLibraryDetailKey.forTarget(target);
    final subscription = _PreparedWorkSubscription(onChanged);
    final callbacks = _recordCallbacks.putIfAbsent(key, () => {});
    callbacks.add(subscription);
    return () {
      if (!subscription.active) return;
      subscription.active = false;
      final group = _recordCallbacks[key];
      if (group == null) return;
      group.remove(subscription);
      if (group.isEmpty) _recordCallbacks.remove(key);
    };
  }

  void _publishPreparedRecords(Iterable<String>? keys) {
    if (_disposed) return;
    final available = hasPreparedWorkIndex;
    final Iterable<String> targetKeys =
        keys ??
        (_recordCallbacks.isEmpty
            ? _recordListeners.keys.toList(growable: false)
            : _recordListeners.isEmpty
            ? _recordCallbacks.keys.toList(growable: false)
            : <String>{
                ..._recordListeners.keys,
                ..._recordCallbacks.keys,
              }.toList(growable: false));
    for (final key in targetKeys) {
      final listeners = _recordListeners[key];
      final callbacks = _recordCallbacks[key];
      if (listeners == null && callbacks == null) continue;
      final record = available ? _workIndex?.resolvedByKey(key) : null;
      if (listeners != null) {
        for (final listener in listeners.toList(growable: false)) {
          listener.add(record);
        }
      }
      if (callbacks != null) {
        for (final subscription in callbacks.toList(growable: false)) {
          if (!subscription.active) continue;
          try {
            subscription.onChanged(record);
          } catch (error, stackTrace) {
            AppLogService.warning(
              'prepared_work_listener_failed key=$key',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }
    }
  }

  List<LibraryNode> get preparedWorkNodes {
    final revision = preparedWorkNodeRevision;
    if (revision != _preparedNodeRevision) {
      _preparedNodeRevision = revision;
      final nextCache = <AudioDetailTarget, (LibraryWorkRecord, LibraryNode)>{};
      final nodes = <LibraryNode>[];
      for (final record in preparedWorkHeaders) {
        final existing = _preparedNodesByTarget[record.target];
        final node =
            existing != null &&
                LibraryWorkIndexCoordinator.sameBrowseNode(existing.$1, record)
            ? existing.$2
            : _preparedNode(record);
        nextCache[record.target] = (record, node);
        nodes.add(node);
      }
      _preparedNodesByTarget
        ..clear()
        ..addAll(nextCache);
      _preparedNodes = List.unmodifiable(nodes);
    }
    return _preparedNodes;
  }

  AudioLibraryCategorySnapshot categorySnapshot() {
    final contentRev = preparedWorkContentRevision;
    final detailRev = detailCacheService.revision;
    final revision = (contentRev, _service.structureRevision, detailRev);
    if (_preparedCategoryRevision != revision) {
      final previous = _preparedCategory;
      final prevRev = _preparedCategoryRevision;
      final pendingKeys = _preparedCategoryPendingDetails;
      if (previous != null &&
          prevRev != null &&
          prevRev.$1 == contentRev &&
          prevRev.$2 == _service.structureRevision &&
          pendingKeys != null) {
        if (pendingKeys.isEmpty) {
          _preparedCategoryRevision = revision;
          return previous;
        }
        final changes = <AudioDetailTarget, AudioDetail>{};
        for (final key in pendingKeys) {
          final detail = detailCacheService.resolvedDetailByKey(key);
          if (detail != null) {
            changes[detail.target] = detail;
          }
        }
        pendingKeys.clear();
        _preparedCategoryRevision = revision;
        if (changes.isNotEmpty) {
          _preparedCategory = previous.withDetailChanges(
            changes,
            detailRevision: detailRev,
          );
        }
        return _preparedCategory!;
      }
      _preparedCategoryRevision = revision;
      _preparedCategoryPendingDetails = <String>{};
      _preparedCategory = AudioLibraryCategorySnapshot(
        entries: [
          for (final work in preparedWorkHeaders)
            AudioLibraryCategoryEntry(
              target: work.target,
              title: work.title,
              indexedHasSubtitle: work.hasSubtitle,
              path: work.target.targetPath,
              isFolder: work.target.isLibraryRootFolder,
              detail:
                  resolveDetail(work.target) ??
                  work.detail ??
                  AudioDetail.empty(work.target),
              tracks: [if (work.firstTrack != null) work.firstTrack!],
            ),
        ],
        structureRevision: _service.structureRevision,
        detailRevision: detailRev,
      );
    }
    return _preparedCategory!;
  }

  Future<List<LibraryNode>> loadTree() {
    final revision = preparedWorkContentRevision;
    if (_preparedTreeRevision == revision && _preparedTree != null) {
      return _preparedTree!;
    }
    _preparedTreeRevision = revision;
    late final Future<List<LibraryNode>> pending;
    pending =
        () async {
          final works = await _workIndexStore!.loadWorkIndexes(forSearch: true);
          final tagsByPath = <String, List<String>>{};
          for (final track in _service.library) {
            if (track.tags.isNotEmpty) {
              tagsByPath[track.path] = track.tags;
            }
          }
          final tree = await prepareIndexedLibraryTree(
            works,
            trackTagsByPath: tagsByPath,
          );
          if (revision != preparedWorkContentRevision) {
            return loadTree();
          }
          return tree;
        }().then(
          (tree) => tree,
          onError: (Object error, StackTrace stack) {
            if (identical(_preparedTree, pending)) _preparedTree = null;
            Error.throwWithStackTrace(error, stack);
          },
        );
    return _preparedTree = pending;
  }

  /// Uses the FTS5 trigram index to pre-narrow candidate works for [query]
  /// without loading the entire work tree into memory.
  ///
  /// Returns `null` when FTS5 cannot safely pre-narrow the query (e.g. empty
  /// text or terms shorter than 3 code points), signaling the caller to fall
  /// back to [loadTree].
  Future<List<LibraryNode>?> searchTree(String query) async {
    final elements = parseSearchElements(query);
    if (elements == null || (elements.all.isEmpty && elements.any.isEmpty)) {
      return null;
    }
    final store = _workIndexStore;
    if (store == null) return null;
    final matchedTargets = await store.searchWorkTargets(
      requiredTerms: elements.all,
      optionalTerms: elements.any,
    );
    if (matchedTargets == null) return null;
    if (matchedTargets.isEmpty) return const <LibraryNode>[];
    final works = await store.loadWorkIndexesForTargets(matchedTargets);
    if (works.isEmpty) return const <LibraryNode>[];
    final tagsByPath = <String, List<String>>{};
    for (final work in works) {
      for (final entry in work.entries) {
        if (entry.kind != LibraryWorkEntryKind.audio &&
            entry.kind != LibraryWorkEntryKind.video) {
          continue;
        }
        final track = _service.trackByPath(entry.sourcePath);
        if (track != null && track.tags.isNotEmpty) {
          tagsByPath[entry.sourcePath] = track.tags;
        }
      }
    }
    return prepareIndexedLibraryTree(works, trackTagsByPath: tagsByPath);
  }

  LibraryNode _preparedNode(LibraryWorkRecord record) {
    if (!record.target.isLibraryRootFolder) {
      return TrackNode(
        record.firstTrack ??
            MusicTrack(
              path: record.target.targetPath,
              displayName: record.title,
              groupKey: record.sourceRoot,
              groupTitle: '',
              groupSubtitle: '',
              isSingle: true,
              duration: Duration(milliseconds: record.durationMs),
            ),
      );
    }
    return FolderNode(record.title, record.target.targetPath)..cacheTreeMetrics(
      totalTrackCount: record.trackCount,
      leafFolderCount: 1,
      firstTrack: record.firstTrack,
      totalDuration: Duration(milliseconds: record.durationMs),
      trackDatesCached: true,
      earliestScannedAt: record.addedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(record.addedAtMs!),
      latestPlayedAt: record.lastPlayedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(record.lastPlayedAtMs!),
    );
  }

  Future<List<LibraryWorkRecord>> loadPreparedWorkCards({
    int offset = 0,
    int? limit,
  }) => _workIndexStore!.loadWorkCards(offset: offset, limit: limit);

  Future<LibraryWorkRecord?> loadPreparedWork(
    AudioDetailTarget target, {
    bool includeEntries = true,
  }) => _workIndexStore!.loadWorkIndex(target, includeEntries: includeEntries);

  Future<List<LibraryWorkEntry>> loadPreparedWorkDirectory(
    AudioDetailTarget target, {
    String parentPath = '',
  }) => _workIndexStore!.loadWorkDirectory(target, parentPath: parentPath);

  Future<List<MusicTrack>> loadPreparedWorkTracks(
    AudioDetailTarget target,
  ) async {
    final record = await loadPreparedWork(target);
    if (record == null) return const [];
    final paths = [
      for (final entry in record.entries)
        if (entry.kind == LibraryWorkEntryKind.audio ||
            entry.kind == LibraryWorkEntryKind.video)
          entry.sourcePath,
    ];
    final tracks = await databaseRepository.loadTrackDetails(paths);
    return [for (final source in paths) ?tracks[source]];
  }

  Future<void> restore() async {
    if (!supportsPreparedWorkIndex) return;
    _workIndex ??= LibraryWorkIndexCoordinator(
      store: _workIndexStore!,
      details: detailCacheService,
      loadCards: loadCards,
      currentWork: _currentWorkForPreparation,
      prepare: (work, detail, previous, refreshFiles, isCurrent) async {
        final cover = _coverArtwork();
        if (cover == null) {
          throw StateError(
            'Cover runtime must be configured before preparing the library.',
          );
        }
        final texts = _preparationTexts ??= WorkTextService(
          platformGateway: _fileCacheGateway,
          combineWindowsLocalDiscovery: true,
        );
        return LibraryWorkPreparationService(
          workTextService: texts,
          coverArtwork: cover,
        ).prepare(
          work: work,
          detail: detail,
          sourceRoot: _service.libraryRootForPath(work.path) ?? work.path,
          previous: previous,
          refreshFiles: refreshFiles,
          isCurrent: isCurrent,
        );
      },
      waitForWrites: waitForWrites,
      catalogRevision: () => _service.structureRevision,
      inputFingerprint: LibraryWorkPreparationService.inputFingerprint,
      onRecordsChanged: _publishPreparedRecords,
      progress: progress,
    );
    _workDetailSubscription ??= detailCacheService.changes.listen((change) {
      if (change.targetKeys == null) {
        _preparedCategoryPendingDetails = null;
      } else {
        _preparedCategoryPendingDetails?.addAll(change.targetKeys!);
      }
      if (_service.slice.state.isInitialized) {
        _workIndex?.detailChanged(
          change,
          scheduleRefresh:
              !_preparingWorks &&
              !_service.isScanning &&
              !_pathMutationPending(),
        );
      }
    });
    _workIndexSubscription ??= _workIndex!.changes.listen(_preparedChanges.add);
    _workIndexContentSubscription ??= _workIndex!.contentChanges.listen(
      _preparedContentChanges.add,
    );
    await _workIndex!.restore();
  }

  void trackChanged(AudioDetailTarget target) {
    _workIndex?.trackChanged(
      target,
      scheduleRefresh: !_preparingWorks && !_service.isScanning,
    );
  }

  void updatePlaybackTime(AudioDetailTarget target, MusicTrack track) =>
      _workIndex?.updatePlaybackTime(target, track);

  Future<void> refreshCover(String folderPath, String coverPath) async {
    final index = _workIndex;
    final artwork = _coverArtwork();
    if (index == null || artwork == null) return;
    await index.refreshSavedCover(
      AudioDetailTarget.libraryRootFolder(folderPath),
      resolvedCover: () => artwork.resolvedForFolder(folderPath) ?? coverPath,
      buildThumbnail: (source) =>
          artwork.prepareLibraryThumbnail(source, maxEdge: 640),
    );
  }

  LibraryNode _currentWorkForPreparation(LibraryNode card) {
    if (card is TrackNode) {
      return TrackNode(_service.trackByPath(card.path) ?? card.track);
    }
    if (card is! FolderNode) return card;
    final originals = card.allTracks;
    if (originals.every(
      (track) => identical(_service.trackByPath(track.path), track),
    )) {
      return card;
    }
    final tracks = [
      for (final track in originals) _service.trackByPath(track.path) ?? track,
    ];
    return FolderNode(card.name, card.path)..cacheTreeMetrics(
      totalTrackCount: tracks.length,
      leafFolderCount: card.leafFolderCount,
      firstTrack: tracks.firstOrNull,
      allTracks: tracks,
    );
  }

  Future<void> refresh({
    bool refreshFiles = false,
    AudioDetailTarget? refreshTarget,
    int? previousCatalogRevision,
    bool Function()? isActive,
  }) async {
    final index = _workIndex;
    if (index == null || _disposed) return;
    _preparations++;
    try {
      await index.refresh(
        refreshFiles: refreshFiles,
        refreshTarget: refreshTarget,
        previousCatalogRevision: previousCatalogRevision,
        isActive: isActive,
      );
      _observedWorkStructure = _service.structureRevision;
    } finally {
      _preparations--;
    }
  }

  Future<void> refreshAfterRename(
    AudioDetailTarget target,
    int revision,
  ) async {
    try {
      await refresh(refreshTarget: target, previousCatalogRevision: revision);
    } catch (error, stackTrace) {
      // The source and authoritative catalog already moved. Use the catalog
      // until the derived index can be rebuilt, without failing the rename.
      _workIndex?.invalidateAfterRename();
      _workIndex?.schedule(
        refreshTarget: target,
        previousCatalogRevision: revision,
      );
      AppLogService.warning(
        'library_rename_index_refresh_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void scheduleInitial(Future<void> Function() prepare) {
    if (_workIndex == null) return;
    final generation = _service.libraryDerivedGeneration;
    unawaited(
      Future<void>(() async {
        if (_disposed || generation != _service.libraryDerivedGeneration) {
          return;
        }
        try {
          await prepare();
        } on AudioDetailOperationCancelled {
          // A new catalog operation took over the scan.
        } catch (error, stackTrace) {
          AppLogService.warning(
            'library_work_index_startup_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }),
    );
  }

  bool get isRestored => _workIndex != null;

  Future<void> whilePreparing(Future<void> Function() prepare) async {
    _preparations++;
    try {
      await prepare();
    } finally {
      _preparations--;
    }
  }

  void catalogChanged({
    required bool wasInitialized,
    required bool wasScanning,
  }) {
    if (!_disposed &&
        wasInitialized &&
        !wasScanning &&
        !_preparingWorks &&
        !_pathMutationPending() &&
        !_service.isScanning &&
        _observedWorkStructure != _service.structureRevision) {
      _observedWorkStructure = _service.structureRevision;
      _workIndex?.schedule();
    }
  }

  Future<void> reset() async => _workIndex?.reset();
  Future<void> flush() async => _workIndex?.flush();

  Future<void> dispose() async {
    _disposed = true;
    await _workDetailSubscription?.cancel();
    await _workIndex?.dispose();
    await _workIndexSubscription?.cancel();
    await _workIndexContentSubscription?.cancel();
    // Offstage consumers can pause UI streams through shutdown.
    unawaited(_preparedChanges.close());
    unawaited(_preparedContentChanges.close());
    final listeners = _recordListeners.values.expand((group) => group).toList();
    _recordListeners.clear();
    for (final group in _recordCallbacks.values) {
      for (final subscription in group) {
        subscription.active = false;
      }
    }
    _recordCallbacks.clear();
    for (final listener in listeners) {
      unawaited(listener.close());
    }
    await _preparationTexts?.dispose();
  }
}

final class _PreparedWorkSubscription {
  _PreparedWorkSubscription(this.onChanged);

  final void Function(LibraryWorkRecord?) onChanged;
  bool active = true;
}
