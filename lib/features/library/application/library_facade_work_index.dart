part of 'library_facade.dart';

extension LibraryPreparedWorks on LibraryFacade {
  bool get supportsPreparedWorkIndex =>
      _workIndexStore != null &&
      _persistenceCoordinator.enabled &&
      _coverArtworkCacheService != null;
  bool get hasPreparedWorkIndex =>
      _workIndex?.initialized == true && _workIndex!.usable;
  int get preparedWorkRevision => _workIndex?.revision ?? 0;
  int get preparedWorkContentRevision => _workIndex?.contentRevision ?? 0;
  int get preparedWorkCount => _workIndex?.headers.length ?? 0;
  Object? get preparedWorkError => _workIndex?.error;
  Stream<int> get preparedWorkChanges => _preparedChanges.stream;
  Stream<int> get preparedWorkContentChanges => _preparedContentChanges.stream;
  List<LibraryWorkRecord> get preparedWorkHeaders =>
      _workIndex?.headers ?? const [];

  LibraryWorkRecord? resolvedPreparedWork(AudioDetailTarget target) =>
      hasPreparedWorkIndex ? _workIndex?.resolved(target) : null;

  List<LibraryNode> get preparedWorkNodes {
    final headers = preparedWorkHeaders;
    if (!identical(headers, _preparedNodeHeaders)) {
      _preparedNodeHeaders = headers;
      final nextCache = <AudioDetailTarget, (LibraryWorkRecord, LibraryNode)>{};
      final nodes = <LibraryNode>[];
      for (final record in headers) {
        final existing = _preparedNodesByTarget[record.target];
        final node = existing != null && identical(existing.$1, record)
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

  AudioLibraryCategorySnapshot _preparedCategorySnapshot() {
    final contentRev = preparedWorkContentRevision;
    final detailRev = detailCacheService.revision;
    final revision = (contentRev, structureRevision, detailRev);
    if (_preparedCategoryRevision != revision) {
      final previous = _preparedCategory;
      final prevRev = _preparedCategoryRevision;
      final pendingKeys = _preparedCategoryPendingDetails;
      if (previous != null &&
          prevRev != null &&
          prevRev.$1 == contentRev &&
          prevRev.$2 == structureRevision &&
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
              path: work.target.targetPath,
              isFolder: work.target.isLibraryRootFolder,
              detail:
                  resolvedAudioDetail(work.target) ??
                  work.detail ??
                  AudioDetail.empty(work.target),
              tracks: [if (work.firstTrack != null) work.firstTrack!],
            ),
        ],
        structureRevision: structureRevision,
        detailRevision: detailRev,
      );
    }
    return _preparedCategory!;
  }

  Future<List<LibraryNode>> _loadPreparedTree() {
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
            return _loadPreparedTree();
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

  Future<void> _restoreWorkIndex() async {
    if (!supportsPreparedWorkIndex) return;
    _workIndex ??= LibraryWorkIndexCoordinator(
      store: _workIndexStore!,
      details: detailCacheService,
      loadCards: () async => (await ensureCardSnapshot()).tree,
      currentWork: _currentWorkForPreparation,
      prepare: (work, detail, previous, refreshFiles, isCurrent) async {
        final cover = _coverArtworkCacheService;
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
          sourceRoot: libraryRootForPath(work.path) ?? work.path,
          previous: previous,
          refreshFiles: refreshFiles,
          isCurrent: isCurrent,
        );
      },
      waitForWrites: () async {
        await _catalogWrites.flushPendingBatches();
        await _persistenceCoordinator.flush();
        await detailCacheService.waitForPendingOperations();
      },
      catalogRevision: () => _service.structureRevision,
      inputFingerprint: LibraryWorkPreparationService.inputFingerprint,
      progress: (title, processed, total) => setScanProgress(
        currentFolder: title,
        stage: FolderScanStage.preparingWorks,
        processed: processed,
        total: total,
      ),
    );
    _workDetailSubscription ??= detailCacheService.changes.listen((change) {
      if (change.targetKeys == null) {
        _preparedCategoryPendingDetails = null;
      } else {
        _preparedCategoryPendingDetails?.addAll(change.targetKeys!);
      }
      if (state.isInitialized) {
        _workIndex?.detailChanged(
          change,
          scheduleRefresh:
              !_preparingWorks &&
              !_service.isScanning &&
              _pathMutationCompletion == null,
        );
      }
    });
    _workIndexSubscription ??= _workIndex!.changes.listen(_preparedChanges.add);
    _workIndexContentSubscription ??= _workIndex!.contentChanges.listen(
      _preparedContentChanges.add,
    );
    await _workIndex!.restore();
  }

  void _markPreparedTrackChanged(MusicTrack track) {
    _workIndex?.trackChanged(
      audioDetailTargetForTrack(track),
      scheduleRefresh: !_preparingWorks && !_service.isScanning,
    );
  }

  Future<void> _refreshPreparedCover(
    String folderPath,
    String coverPath,
  ) async {
    final index = _workIndex;
    final artwork = _coverArtworkCacheService;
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
      return TrackNode(trackByPath(card.path) ?? card.track);
    }
    if (card is! FolderNode) return card;
    final originals = card.allTracks;
    if (originals.every((track) => identical(trackByPath(track.path), track))) {
      return card;
    }
    final tracks = [
      for (final track in originals) trackByPath(track.path) ?? track,
    ];
    return FolderNode(card.name, card.path)..cacheTreeMetrics(
      totalTrackCount: tracks.length,
      leafFolderCount: card.leafFolderCount,
      firstTrack: tracks.firstOrNull,
      allTracks: tracks,
    );
  }

  Future<void> _refreshPreparedWorks({
    bool refreshFiles = false,
    AudioDetailTarget? refreshTarget,
    int? previousCatalogRevision,
    bool Function()? isActive,
  }) async {
    final index = _workIndex;
    if (index == null || _disposed) return;
    _preparingWorks = true;
    try {
      await index.refresh(
        refreshFiles: refreshFiles,
        refreshTarget: refreshTarget,
        previousCatalogRevision: previousCatalogRevision,
        isActive: isActive,
      );
      _observedWorkStructure = _service.structureRevision;
    } finally {
      _preparingWorks = false;
    }
  }

  Future<void> _refreshAfterRename(
    AudioDetailTarget target,
    int revision,
  ) async {
    try {
      await _refreshPreparedWorks(
        refreshTarget: target,
        previousCatalogRevision: revision,
      );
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

  void _scheduleInitialWorkPreparation() {
    if (_workIndex == null) return;
    final generation = _service.libraryDerivedGeneration;
    unawaited(
      Future<void>(() async {
        if (_disposed || generation != _service.libraryDerivedGeneration) {
          return;
        }
        try {
          await prepareLibraryWorks();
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
}
