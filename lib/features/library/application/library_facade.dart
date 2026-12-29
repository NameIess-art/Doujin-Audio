import 'dart:async';
import 'dart:collection';

import '../../../core/app_language.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/persistence/json_document_store.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../player/domain/playback_library_catalog.dart';
import 'audio_detail_cache_service.dart';
import 'audio_detail_repository.dart';
import 'cover_artwork_cache_service.dart';
import 'dlsite_metadata_query.dart';
import 'dlsite_metadata_service.dart';
import 'library_snapshot_cache_service.dart';
import 'library_startup_maintenance_coordinator.dart';
import 'library_catalog.dart';
import 'library_catalog_write_coordinator.dart';
import 'library_entry_editor_service.dart';
import 'library_scan_models.dart';
import 'library_metadata_coordinator.dart';
import 'library_metadata_source.dart';
import 'library_mutation_coordinator.dart';
import 'library_persistence_coordinator.dart';
import 'library_service.dart';
import 'library_facade_work_index.dart';
import '../domain/audio_library_category.dart';
import '../domain/audio_detail_store.dart';
import '../domain/library_node.dart';
import '../domain/library_entry.dart';
import '../domain/library_persistence_repository.dart';
import 'library_state_models.dart';
import '../domain/library_work_index.dart';
import '../domain/library_work_index_store.dart';

export 'library_mutation_coordinator.dart'
    show
        AudioDetailRenameException,
        AudioDetailRenameResult,
        LibraryRemovalKind;

/// Coordinates library services while mutable state stays in [LibraryService].
final class LibraryFacade
    implements
        LibraryCatalog,
        PlaybackLibraryCatalog,
        LibraryCatalogPreparation {
  LibraryFacade({
    required this.databaseRepository,
    required this.detailCacheService,
    required this.metadataService,
    required this.asmrMetadataService,
    this.japaneseMetadataService,
    required LibraryService service,
    required this.snapshotCacheService,
    LibraryWorkIndexStore? workIndexStore,
    LibraryEntryEditorService? entryEditorService,
    CoverArtworkCacheService? coverArtworkCacheService,
    FileCachePlatformGateway? fileCacheGateway,
  }) : _service = service,
       _workIndexStore = workIndexStore,
       entryEditorService = entryEditorService ?? LibraryEntryEditorService(),
       _coverArtworkCacheService = coverArtworkCacheService,
       _fileCacheGateway =
           fileCacheGateway ?? FileCachePlatformGateway.instance;

  factory LibraryFacade.create({
    required LibraryPersistenceRepository databaseRepository,
    AudioDetailStore? audioDetailStore,
    JsonDocumentStore? jsonDocumentStore,
    AudioDetailRepository? detailRepository,
    AudioDetailCacheService? detailCacheService,
    DlsiteMetadataService? metadataService,
    LibraryMetadataSource? asmrMetadataService,
    LibraryMetadataSource? japaneseMetadataService,
    LibraryService? service,
    LibrarySnapshotCacheService? snapshotCacheService,
    LibraryWorkIndexStore? workIndexStore,
    LibraryEntryEditorService? entryEditorService,
    CoverArtworkCacheService? coverArtworkCacheService,
    FileCachePlatformGateway? fileCacheGateway,
  }) {
    final resolvedAudioDetailStore =
        audioDetailStore ??
        (databaseRepository is AudioDetailStore
            ? databaseRepository as AudioDetailStore
            : throw ArgumentError.value(
                databaseRepository,
                'databaseRepository',
                'must also implement AudioDetailStore',
              ));
    final resolvedDetailCache =
        detailCacheService ??
        AudioDetailCacheService(
          repository:
              detailRepository ??
              AudioDetailRepository(
                databaseRepository: resolvedAudioDetailStore,
                jsonDocumentStore: jsonDocumentStore,
              ),
        );
    final resolvedService = service ?? LibraryService();
    return LibraryFacade(
      databaseRepository: databaseRepository,
      detailCacheService: resolvedDetailCache,
      metadataService: metadataService ?? DlsiteMetadataService(),
      asmrMetadataService: asmrMetadataService,
      japaneseMetadataService: japaneseMetadataService,
      service: resolvedService,
      workIndexStore: workIndexStore,
      snapshotCacheService:
          snapshotCacheService ??
          LibrarySnapshotCacheService(
            libraryService: resolvedService,
            detailCacheService: resolvedDetailCache,
          ),
      entryEditorService: entryEditorService ?? LibraryEntryEditorService(),
      coverArtworkCacheService: coverArtworkCacheService,
      fileCacheGateway: fileCacheGateway,
    );
  }

  final LibraryPersistenceRepository databaseRepository;
  final LibraryWorkIndexStore? _workIndexStore;
  final AudioDetailCacheService detailCacheService;
  final DlsiteMetadataService metadataService;
  final LibraryMetadataSource? asmrMetadataService;
  final LibraryMetadataSource? japaneseMetadataService;
  final LibraryService _service;
  final LibrarySnapshotCacheService snapshotCacheService;
  final LibraryEntryEditorService entryEditorService;
  final FileCachePlatformGateway _fileCacheGateway;
  late final LibraryPersistenceCoordinator _persistenceCoordinator =
      LibraryPersistenceCoordinator(
        repository: databaseRepository,
        service: _service,
      );
  late final LibraryCatalogWriteCoordinator _catalogWrites =
      LibraryCatalogWriteCoordinator(
        service: _service,
        databaseRepository: databaseRepository,
        snapshotCacheService: snapshotCacheService,
        persistenceCoordinator: _persistenceCoordinator,
        coverArtwork: () => _coverArtworkCacheService,
        syncState: _syncStateSlice,
      );
  late final LibraryMetadataCoordinator _metadataCoordinator =
      LibraryMetadataCoordinator(
        databaseRepository: databaseRepository,
        detailCacheService: detailCacheService,
        metadataService: metadataService,
        asmrMetadataService: asmrMetadataService,
        japaneseMetadataService: japaneseMetadataService,
        service: _service,
        snapshotCacheService: snapshotCacheService,
        coverArtwork: () => coverArtworkCacheService,
        syncState: _syncStateSlice,
        notifyCoverChanged: () => _coverChangeHandler?.call(),
        onCoverSaved: _preparedWorks.refreshCover,
      );
  late final LibraryMutationCoordinator _mutationCoordinator =
      LibraryMutationCoordinator(
        databaseRepository: databaseRepository,
        detailCacheService: detailCacheService,
        service: _service,
        snapshotCacheService: snapshotCacheService,
        entryEditorService: entryEditorService,
        persistenceCoordinator: _persistenceCoordinator,
        coverArtwork: () => coverArtworkCacheService,
        catalogWrites: _catalogWrites,
        deleteAudioDetail: _metadataCoordinator.deleteAudioDetail,
        syncState: _syncStateSlice,
      );
  CoverArtworkCacheService? _coverArtworkCacheService;
  bool _disposed = false;
  Future<void>? _loadFuture;
  late final _preparedWorks = LibraryPreparedWorks(
    store: _workIndexStore,
    service: _service,
    persistenceEnabled: () => _persistenceCoordinator.enabled,
    detailCacheService: detailCacheService,
    resolveDetail: resolvedAudioDetail,
    databaseRepository: databaseRepository,
    loadCards: () async => (await ensureCardSnapshot()).tree,
    waitForWrites: _flushCatalogWrites,
    coverArtwork: () => _coverArtworkCacheService,
    fileCacheGateway: _fileCacheGateway,
    pathMutationPending: () => _pathMutationCompletion != null,
    progress: (title, processed, total) => setScanProgress(
      currentFolder: title,
      stage: FolderScanStage.preparingWorks,
      processed: processed,
      total: total,
    ),
  );
  int _scanOperationGeneration = 0;
  Completer<void>? _scanCompletion;
  Completer<void>? _pathMutationCompletion;
  bool _interactionPaused = false;
  bool _background = false;
  void Function()? _coverChangeHandler;
  late final LibraryStartupMaintenanceCoordinator
  _startupMaintenanceCoordinator =
      LibraryStartupMaintenanceCoordinator.forLibrary(
        waitForUiIdle: _waitForContinuousUiIdle,
        cleanupOrphanedImports: () =>
            AppCacheService.cleanupOrphanedPersistentImports(
              (candidate) => _service.trackByPath(candidate) != null,
            ),
        libraryService: _service,
        repository: databaseRepository,
        metadataCoordinator: _metadataCoordinator,
        coverArtwork: () => coverArtworkCacheService,
      );

  LibraryState get state => _service.slice.state;
  Stream<LibraryState> get states => _service.slice.stream;
  // Cancellation stops mutations before the scan has released its lease.
  @override
  Future<void> get scanIdle => _scanCompletion?.future ?? Future<void>.value();

  Future<void> waitForScanAvailability() async {
    while (true) {
      final operation = _scanCompletion ?? _pathMutationCompletion;
      if (operation == null) return;
      await operation.future;
    }
  }

  List<LibraryNode> get libraryCards => snapshotCacheService.cards;
  @override
  List<MusicTrack> get library =>
      UnmodifiableListView<MusicTrack>(_service.library);
  @override
  int get structureRevision => _service.structureRevision;
  int get trackLookupRevision => _service.libraryDerivedGeneration;
  @override
  int get contentRevision => _service.contentRevision;

  int get playbackTimeRevision => _catalogWrites.playbackTimeRevision;
  @override
  int get coverGeneration => coverArtworkCacheService.generation;
  int get scanRevision => _service.scanGenerationSeed;
  bool get persistedUriReferencesReady => state.isInitialized;
  int get persistedUriReferenceRevision => structureRevision;
  Set<String> get persistedContentUris => <String>{
    ..._service.watchedFolders.where(PathMatcher.isContentUri),
    ..._service.watchedLibraries.where(PathMatcher.isContentUri),
    ..._service.library
        .map((track) => track.path)
        .where(PathMatcher.isContentUri),
  };
  @override
  List<String> get watchedFolders => _service.watchedFoldersSnapshot;
  @override
  List<String> get watchedLibraries =>
      UnmodifiableListView<String>(_service.watchedLibraries);
  @override
  bool get isScanning => _service.isScanning;
  bool get isBackgroundScanning => _service.isBackgroundScanning;
  @override
  int get scanFoundCount => _service.scanFoundCount;
  @override
  int get scanDuplicateCount => _service.scanDuplicateCount;
  @override
  int get scanFailureCount => _service.scanFailureCount;
  AudioLibraryCategorySnapshot? get categorySnapshot => hasPreparedWorkIndex
      ? _preparedWorks.categorySnapshot()
      : snapshotCacheService.categorySnapshotSync;

  Future<List<AudioDetail>?> loadAudioDetailsByListenStatus(
    WorkListenStatus status,
  ) async {
    final Object store = databaseRepository;
    if (store is AudioDetailFastQueryStore) {
      return store.loadByListenStatus(status);
    }
    return null;
  }

  Future<List<MusicTrack>> loadPlaybackStartupTracks(Set<String> paths) =>
      _persistenceCoordinator.loadPlaybackStartupTracks(paths);

  Future<void> loadPersistedState() {
    if (_disposed || state.isInitialized) return Future<void>.value();
    final inFlight = _loadFuture;
    if (inFlight != null) return inFlight;
    late final Future<void> request;
    request = _loadPersistedState().whenComplete(() {
      if (identical(_loadFuture, request)) _loadFuture = null;
    });
    return _loadFuture = request;
  }

  Future<void> _loadPersistedState() async {
    final generation = ++_service.libraryDerivedGeneration;
    final (persisted, _) = await (
      _persistenceCoordinator.load(),
      _preparedWorks.restore(),
    ).wait;
    if (_disposed || generation != _service.libraryDerivedGeneration) return;

    _persistenceCoordinator.installCatalogSettings(persisted);
    _catalogWrites.applyDerivedSnapshot(persisted.derived);
    // Startup caches shallow cards; nested trees stay lazy until requested.
    _syncStateSlice(isInitialized: true);
    _preparedWorks.scheduleInitial(prepareLibraryWorks);
  }

  Future<void> prepareForPersistedStateReset() async {
    _metadataCoordinator.prepareForReset();
    cancelScan();
    await waitForScanAvailability();
    await _preparedWorks.reset();
    await _startupMaintenanceCoordinator.cancelAndWait();
    await _catalogWrites.flushPendingBatches();
    await _persistenceCoordinator.prepareForReset();
    await detailCacheService.suspendAndWait();
  }

  Future<void> flushPendingPersistence() async {
    await _pathMutationCompletion?.future;
    await _flushCatalogWrites();
    await _preparedWorks.flush();
  }

  Future<void> _flushCatalogWrites() async {
    await _catalogWrites.flushPendingBatches();
    await _persistenceCoordinator.flush();
    await detailCacheService.waitForPendingOperations();
  }

  Future<void> resetPersistedState() async {
    _service.libraryDerivedGeneration++;
    await prepareForPersistedStateReset();
    cancelPendingScanProgressNotification();
    _catalogWrites.resetPersistedState();
    snapshotCacheService.clear();
    _coverArtworkCacheService?.invalidateAll();
    detailCacheService.resume();
    _loadFuture = null;
    _syncStateSlice(isInitialized: false);
  }

  List<LibraryNode> get libraryTree {
    if (snapshotCacheService.treeSnapshotRevision !=
        _service.structureRevision) {
      unawaited(loadLibraryTree());
    }
    return snapshotCacheService.tree;
  }

  Future<List<LibraryNode>> loadLibraryTree() async {
    if (hasPreparedWorkIndex) return _preparedWorks.loadTree();
    final snapshot = await snapshotCacheService.treeSnapshot(
      onCommitted: _syncStateSlice,
    );
    return snapshot.tree;
  }

  Future<List<LibraryNode>?> searchPreparedLibraryTree(String query) async {
    if (!hasPreparedWorkIndex) return null;
    return _preparedWorks.searchTree(query);
  }

  Future<FolderNode?> loadLibraryFolderTree(String folderPath) =>
      snapshotCacheService.loadFolderTree(folderPath);

  FolderNode? resolvedLibraryFolderTree(String folderPath) =>
      snapshotCacheService.resolvedFolderTree(folderPath);

  String? libraryRootForPath(String entityPath) =>
      _service.libraryRootForPath(entityPath);

  Future<AudioLibraryCategorySnapshot> audioLibraryCategorySnapshot({
    void Function()? onCommitted,
    bool Function()? isActive,
  }) async {
    if (hasPreparedWorkIndex) {
      final snapshot = _preparedWorks.categorySnapshot();
      onCommitted?.call();
      return snapshot;
    }
    return snapshotCacheService.categorySnapshot(
      isActive: isActive,
      onCommitted: () {
        _syncStateSlice();
        onCommitted?.call();
      },
    );
  }

  Future<AudioDetailLoadResult> loadAudioDetail(
    AudioDetailTarget target, {
    bool Function()? isActive,
  }) => _metadataCoordinator.loadAudioDetail(target, isActive: isActive);

  Future<AudioDetailSaveResult> saveAudioDetail(
    AudioDetail detail, {
    bool preserveExistingDuration = false,
  }) => _metadataCoordinator.saveAudioDetail(
    detail,
    preserveExistingDuration: preserveExistingDuration,
  );

  Future<AudioDetailSaveResult> saveAudioUserReview(
    AudioDetailTarget target, {
    required WorkListenStatus? listenStatus,
    required int? userRating,
    required String reviewText,
    DateTime? updatedAt,
    bool deferCategoryUpdate = false,
  }) => _metadataCoordinator.saveAudioUserReview(
    target,
    listenStatus: listenStatus,
    userRating: userRating,
    reviewText: reviewText,
    updatedAt: updatedAt,
    deferCategoryUpdate: deferCategoryUpdate,
  );

  Future<void> refreshSyncedAudioDetails(Iterable<AudioDetailTarget> targets) =>
      _metadataCoordinator.refreshSyncedAudioDetails(targets);

  Future<AudioDetailSaveResult> saveMissingLibraryDuration(
    AudioDetailTarget target,
    Duration duration,
  ) => _metadataCoordinator.saveMissingDuration(target, duration);

  Future<bool> exportTimeSegmentLabels(String trackKey) =>
      _metadataCoordinator.exportTimeSegmentLabels(trackKey);

  @override
  Future<AudioDetailBackupImportResult> importAudioDetailBackups({
    bool onlyMissing = false,
  }) => _metadataCoordinator.importBackups(onlyMissing: onlyMissing);

  @override
  Future<void> prefillAudioDetailRjCodeFromText(
    String folderPath,
    String displayName,
  ) => _metadataCoordinator.prefillRjCode(
    AudioDetailTarget.libraryRootFolder(folderPath),
    displayName,
  );

  AudioDetailTarget audioDetailTargetForTrack(MusicTrack track) =>
      _metadataCoordinator.targetForTrack(track);

  AudioDetailTarget canonicalAudioDetailTarget(AudioDetailTarget target) =>
      _metadataCoordinator.canonicalTarget(target);

  AudioDetailTarget audioDetailTargetForPath(String trackPath) =>
      _metadataCoordinator.targetForPath(trackPath);

  @override
  Future<void> backfillMissingLibraryDurations({
    Future<Duration?> Function(String path)? durationReader,
  }) => _metadataCoordinator.backfillMissingDurations(
    durationReader: durationReader,
    waitForIdle: () => _waitForContinuousUiIdle(Duration.zero, () => _disposed),
  );

  bool get supportsPreparedWorkIndex =>
      _preparedWorks.supportsPreparedWorkIndex;
  bool get hasPreparedWorkIndex => _preparedWorks.hasPreparedWorkIndex;
  int get preparedWorkContentRevision =>
      _preparedWorks.preparedWorkContentRevision;
  int get preparedWorkNodeRevision => _preparedWorks.preparedWorkNodeRevision;
  int preparedWorkOrderingRevision(LibrarySortCriterion criterion) =>
      _preparedWorks.preparedWorkOrderingRevision(criterion);
  int get preparedWorkCount => _preparedWorks.preparedWorkCount;
  Object? get preparedWorkError => _preparedWorks.preparedWorkError;
  Stream<int> get preparedWorkChanges => _preparedWorks.preparedWorkChanges;
  Stream<int> get preparedWorkContentChanges =>
      _preparedWorks.preparedWorkContentChanges;
  List<LibraryWorkRecord> get preparedWorkHeaders =>
      _preparedWorks.preparedWorkHeaders;
  List<LibraryNode> get preparedWorkNodes => _preparedWorks.preparedWorkNodes;
  LibraryWorkRecord? resolvedPreparedWork(AudioDetailTarget target) =>
      _preparedWorks.resolvedPreparedWork(target);
  Stream<LibraryWorkRecord?> watchPreparedWork(AudioDetailTarget target) =>
      _preparedWorks.watchPreparedWork(target);
  void Function() listenPreparedWork(
    AudioDetailTarget target,
    void Function(LibraryWorkRecord?) onChanged,
  ) => _preparedWorks.listenPreparedWork(target, onChanged);
  Future<List<LibraryWorkRecord>> loadPreparedWorkCards({
    int offset = 0,
    int? limit,
  }) => _preparedWorks.loadPreparedWorkCards(offset: offset, limit: limit);
  Future<LibraryWorkRecord?> loadPreparedWork(
    AudioDetailTarget target, {
    bool includeEntries = true,
  }) => _preparedWorks.loadPreparedWork(target, includeEntries: includeEntries);
  Future<List<LibraryWorkEntry>> loadPreparedWorkDirectory(
    AudioDetailTarget target, {
    String parentPath = '',
  }) =>
      _preparedWorks.loadPreparedWorkDirectory(target, parentPath: parentPath);
  Future<List<MusicTrack>> loadPreparedWorkTracks(AudioDetailTarget target) =>
      _preparedWorks.loadPreparedWorkTracks(target);

  @override
  bool get preparesLibraryWorks => supportsPreparedWorkIndex;

  @override
  Future<void> prepareLibraryWorks({
    bool refreshFiles = false,
    bool Function()? isActive,
  }) async {
    if (!_preparedWorks.isRestored || _coverArtworkCacheService == null) return;
    await _startupMaintenanceCoordinator.cancelAndWait();
    await scanIdle;
    if (_disposed || !(isActive?.call() ?? true)) return;
    final generation = tryBeginScan(source: 'prepare_library');
    if (generation == 0) {
      throw StateError('Library preparation requires the catalog scan lease.');
    }
    bool current() =>
        isScanGenerationActive(generation) && (isActive?.call() ?? true);
    try {
      await _preparedWorks.whilePreparing(() async {
        setScanProgress(stage: FolderScanStage.preparingWorks);
        await _metadataCoordinator.backfillMissingDurations(
          waitForIdle: () async => current(),
        );
        if (!current()) throw const AudioDetailOperationCancelled();
        await _preparedWorks.refresh(
          refreshFiles: refreshFiles,
          isActive: current,
        );
      });
    } finally {
      finishScan(generation);
    }
  }

  Future<Duration?> calculateMissingLibraryDuration(
    String targetPath, {
    Future<Duration?> Function(String path)? durationReader,
    bool Function()? shouldCancel,
  }) => _metadataCoordinator.calculateMissingDuration(
    targetPath,
    durationReader: durationReader,
    waitForIdle: shouldCancel == null
        ? null
        : () => _waitForContinuousUiIdle(Duration.zero, shouldCancel),
  );

  DlsiteMetadataQuery buildDlsiteMetadataQuery(AudioDetail detail) =>
      _metadataCoordinator.buildQuery(detail);

  Future<DlsiteMetadata> fetchPreferredMetadata(
    String rjCode, {
    required AppLanguage language,
    bool forceRefresh = false,
  }) => _metadataCoordinator.fetchPreferredMetadata(
    rjCode,
    language: language,
    forceRefresh: forceRefresh,
  );

  Future<List<DlsiteMetadata>> searchPreferredMetadataByTitles(
    Iterable<String> titles, {
    required AppLanguage language,
    bool forceRefresh = false,
  }) => _metadataCoordinator.searchPreferredMetadata(
    titles,
    language: language,
    forceRefresh: forceRefresh,
  );

  AudioDetail? resolvedAudioDetail(AudioDetailTarget target) =>
      _metadataCoordinator.resolvedDetail(target) ??
      resolvedPreparedWork(target)?.detail;

  @override
  MusicTrack? trackByPath(String trackPath) => _service.trackByPath(trackPath);

  MusicTrack? updatePlaybackHistory({
    required String trackPath,
    required Duration position,
    required DateTime now,
    required bool updatePlayedAt,
  }) {
    final track = _service.libraryByPath[trackPath];
    if (track == null) return null;
    final updated = track.copyWith(
      lastPlayedPosition: position,
      lastPlayedAt: updatePlayedAt ? now : track.lastPlayedAt,
    );
    _catalogWrites.replaceTrackInIndexes(updated);
    if (updatePlayedAt) {
      _preparedWorks.updatePlaybackTime(
        audioDetailTargetForTrack(updated),
        updated,
      );
    }
    return updated;
  }

  Future<void> reloadSyncedTracks(Set<String> trackPaths) async {
    if (trackPaths.isEmpty || _disposed) return;
    final loaded = await databaseRepository.loadTrackDetails(trackPaths);
    if (_disposed || loaded.isEmpty) return;
    for (final track in loaded.values) {
      if (_service.libraryByPath.containsKey(track.path)) {
        _catalogWrites.replaceTrackInIndexes(track);
        _preparedWorks.updatePlaybackTime(
          audioDetailTargetForTrack(track),
          track,
        );
        _preparedWorks.trackChanged(audioDetailTargetForTrack(track));
      }
    }
    snapshotCacheService.clear();
    _syncStateSlice();
  }

  List<String> get activeGroupKeys => _service.activeGroupKeys;

  bool isActiveAllowedFileSystemPath(String candidatePath) =>
      _service.isActiveAllowedFileSystemPath(candidatePath);

  @override
  List<MusicTrack> tracksInGroup(String groupKey, {int? limit}) =>
      List<MusicTrack>.unmodifiable(
        limit == null
            ? _service.tracksByGroup[groupKey] ?? const <MusicTrack>[]
            : (_service.tracksByGroup[groupKey] ?? const <MusicTrack>[]).take(
                limit,
              ),
      );
  int compareTracks(MusicTrack first, MusicTrack second) =>
      _service.compareTracks(first, second);
  String? resolvedCoverPathForTrack(MusicTrack? track, {String? trackPath}) =>
      coverArtworkCacheService.resolvedForTrack(track, trackPath: trackPath);

  @override
  String? resolvedPlaybackCoverPathForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => coverArtworkCacheService.resolvedForPlaybackTrack(
    track,
    trackPath: trackPath,
  );

  String? resolvedCoverPathForRemoteCover(String url) =>
      coverArtworkCacheService.resolvedForRemoteCover(url);

  String? resolvedCoverPathForFolder(String folderPath) =>
      coverArtworkCacheService.resolvedForFolder(folderPath);

  Future<String?> coverPathFutureForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => coverArtworkCacheService.futureForTrack(track, trackPath: trackPath);

  @override
  Future<String?> playbackCoverPathFutureForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => coverArtworkCacheService.futureForPlaybackTrack(
    track,
    trackPath: trackPath,
  );

  Future<String?> coverPathFutureForFolder(String folderPath) =>
      coverArtworkCacheService.futureForFolder(folderPath);

  Future<String?> coverPathFutureForRemoteCover(String url) =>
      coverArtworkCacheService.futureForRemoteCover(url);

  void invalidateRemoteCover(String url, {bool clearFailure = true}) =>
      coverArtworkCacheService.invalidateRemoteCover(
        url,
        clearFailure: clearFailure,
      );

  Future<List<String>> discoverCoverCandidatesInFolder(
    String folderPath, {
    String? selectedCoverPath,
    bool includeVideoFrames = true,
    bool includeEmbeddedCovers = true,
    bool propagateFailure = false,
    bool Function()? isCancelled,
  }) => coverArtworkCacheService.discoverCoverCandidatesInFolder(
    folderPath,
    selectedCoverPath: selectedCoverPath,
    includeVideoFrames: includeVideoFrames,
    includeEmbeddedCovers: includeEmbeddedCovers,
    propagateFailure: propagateFailure,
    isCancelled: isCancelled,
  );

  Future<List<CoverImageReference>> discoverCoverImageReferencesInFolder(
    String folderPath, {
    bool refresh = false,
  }) => coverArtworkCacheService.discoverCoverImageReferencesInFolder(
    folderPath,
    refresh: refresh,
  );

  Future<String?> setFolderManualCover(
    String folderPath,
    String imagePath, {
    bool newlySaved = false,
    String? sourcePath,
  }) => _metadataCoordinator.setFolderManualCover(
    folderPath,
    imagePath,
    newlySaved: newlySaved,
    sourcePath: sourcePath,
  );

  Future<void> invalidateCoverArtwork() async {
    _metadataCoordinator.invalidateCoverArtwork();
    if (hasPreparedWorkIndex) {
      await waitForScanAvailability();
      await prepareLibraryWorks(refreshFiles: true);
    }
  }

  Future<DlsiteMetadataApplyResult> applyDlsiteMetadata(
    AudioDetail detail,
    DlsiteMetadata metadata, {
    required bool saveCover,
    required AppLanguage language,
    bool missingOnly = false,
    bool deferCategoryUpdate = false,
  }) => _metadataCoordinator.applyMetadata(
    detail,
    metadata,
    saveCover: saveCover,
    language: language,
    missingOnly: missingOnly,
    deferCategoryUpdate: deferCategoryUpdate,
  );

  void flushMetadataUpdates() => _metadataCoordinator.flushMetadataUpdates();

  bool isLibraryTrack(String trackPath) {
    if (_service.watchedLibraries.isEmpty) return false;
    final track = _service.trackByPath(trackPath);
    if (track == null) return false;
    final directRoot = _service.mostSpecificWatchedLibrary(track.path);
    if (directRoot != null &&
        PathMatcher.isWithinOrEqual(track.path, directRoot)) {
      return true;
    }
    if (track.groupKey.isNotEmpty) {
      final groupRoot = _service.mostSpecificWatchedLibrary(track.groupKey);
      if (groupRoot != null &&
          PathMatcher.isWithinOrEqual(track.groupKey, groupRoot)) {
        return true;
      }
    }
    return _mutationCoordinator.libraryRootForTrack(trackPath) != null;
  }

  void setInteractionPaused(bool paused) => _interactionPaused = paused;

  void setBackgroundMode(bool value) => _background = value;

  String? libraryEntryDisplayNameForPath(
    String libraryPath,
    String entryPath,
  ) => _service.libraryEntryDisplayNameForPath(libraryPath, entryPath);
  LibraryEntry? libraryEntryForPath(String libraryPath, String entryPath) =>
      _service.libraryEntryForPath(libraryPath, entryPath);
  List<String> excludedTracksForLibrary(String libraryPath) =>
      _service.excludedTracksForLibrary(libraryPath);
  List<String> excludedFoldersForLibrary(String libraryPath) =>
      _service.excludedFoldersForLibrary(libraryPath);
  List<String> childFoldersForLibrary(String libraryPath) =>
      _service.childFoldersForLibrary(libraryPath);

  Set<String> reconcileLibraryDiskSnapshot(
    String libraryPath,
    LibraryEntryDiskSnapshot snapshot,
  ) {
    if (!snapshot.authoritative) return const <String>{};
    final root = PathMatcher.normalize(libraryPath);
    final retainedFolders = _catalogWrites.retainedDiskFolders(root, snapshot);
    // The editor requests another snapshot when the active scan finishes.
    if (_scanOperationGeneration != 0 || _pathMutationCompletion != null) {
      return retainedFolders;
    }
    final completion = _pathMutationCompletion = Completer<void>();
    unawaited(
      _catalogWrites
          .reconcileDiskSnapshot(root, snapshot, retainedFolders)
          .whenComplete(() {
            if (identical(_pathMutationCompletion, completion)) {
              _pathMutationCompletion = null;
            }
            completion.complete();
          }),
    );
    _syncStateSlice();
    return retainedFolders;
  }

  @override
  List<LibraryEntry> libraryEntriesForLibrary(String libraryPath) =>
      _service.libraryEntriesForLibrary(libraryPath);
  @override
  LibraryEntrySnapshot libraryEntrySnapshotForLibrary(String libraryPath) =>
      _service.libraryEntrySnapshotForLibrary(libraryPath);
  @override
  LibraryExclusionMatcher libraryExclusionMatcherForLibrary(
    String libraryPath,
  ) => _service.libraryExclusionMatcherForLibrary(libraryPath);
  @override
  LibraryExclusionSnapshot snapshotLibraryExclusions(String libraryPath) =>
      _service.snapshotLibraryExclusions(libraryPath);
  @override
  bool hasLibraryExclusions(String libraryPath) {
    final normalizedLibraryPath = PathMatcher.normalize(libraryPath);
    return (_service
                .excludedLibraryFolders[normalizedLibraryPath]
                ?.isNotEmpty ??
            false) ||
        (_service.excludedLibraryTracks[normalizedLibraryPath]?.isNotEmpty ??
            false);
  }

  bool isLibraryTrackExplicitlyExcluded(String libraryPath, String trackPath) =>
      _service.isLibraryTrackExplicitlyExcluded(libraryPath, trackPath);
  bool isLibraryFolderExplicitlyExcluded(
    String libraryPath,
    String folderPath,
  ) => _service.isLibraryFolderExplicitlyExcluded(libraryPath, folderPath);
  @override
  bool isLibraryPathExcluded(String libraryPath, String entityPath) =>
      _service.isLibraryPathExcluded(libraryPath, entityPath);

  bool isLibraryPathInheritedExcluded(String libraryPath, String entityPath) =>
      _service.isLibraryPathInheritedExcluded(libraryPath, entityPath);

  @override
  bool isScanGenerationActive(int generation) =>
      _service.isScanning &&
      generation != 0 &&
      generation == _service.scanGeneration;

  @override
  void addWatchedFolder(String folderPath, {bool notify = true}) =>
      _catalogWrites.addWatchedFolder(folderPath, notify: notify);

  @override
  void addWatchedLibrary(String folderPath, {bool notify = true}) =>
      _catalogWrites.addWatchedLibrary(folderPath, notify: notify);

  @override
  void removeWatchedFolder(String folderPath, {bool notify = true}) =>
      _catalogWrites.removeWatchedFolder(folderPath, notify: notify);

  void removeWatchedLibrary(String folderPath, {bool notify = true}) =>
      _catalogWrites.removeWatchedLibrary(folderPath, notify: notify);

  void configurePersistence({required bool enabled}) =>
      _persistenceCoordinator.configure(enabled: enabled);

  void attachTrackRemovalHandler(
    void Function(List<String> removedPaths) handler,
  ) => _catalogWrites.attachTrackRemovalHandler(handler);

  void attachCoverChangeHandler(void Function() handler) {
    _coverChangeHandler ??= handler;
  }

  void detachRuntimeHandlers() {
    _catalogWrites.detachRuntimeHandlers();
    _coverChangeHandler = null;
  }

  @override
  void recordLibraryEntriesForTracks(
    String libraryPath,
    List<MusicTrack> tracks, {
    Iterable<String> folderPaths = const <String>[],
    bool persist = true,
    LibraryExclusionMatcher? exclusionMatcher,
    LibraryEntrySnapshot? entrySnapshot,
  }) => _catalogWrites.recordLibraryEntriesForTracks(
    libraryPath,
    tracks,
    folderPaths: folderPaths,
    persist: persist,
    exclusionMatcher: exclusionMatcher,
    entrySnapshot: entrySnapshot,
  );

  @override
  void addTracks(List<MusicTrack> tracks, {bool persist = true}) =>
      _catalogWrites.addTracks(tracks, persist: persist);

  @override
  void addOrReplaceTracks(
    List<MusicTrack> tracks, {
    bool persist = true,
    bool mergeExistingState = true,
  }) => _catalogWrites.addOrReplaceTracks(
    tracks,
    persist: persist,
    mergeExistingState: mergeExistingState,
  );

  @override
  void removeTracksByPath(Iterable<String> trackPaths) =>
      _catalogWrites.removeTracksByPath(trackPaths);

  @override
  void removeTracksDeletedFromFolder(
    String folderPath,
    Set<String> scannedPaths,
  ) => _catalogWrites.removeTracksDeletedFromFolder(folderPath, scannedPaths);

  @override
  void removeLibraryEntriesDeletedFromFolder(
    String libraryPath,
    String folderPath,
    Set<String> retainedPaths,
  ) => _catalogWrites.removeLibraryEntriesDeletedFromFolder(
    libraryPath,
    folderPath,
    retainedPaths,
  );

  @override
  void removeLibraryEntriesByPaths(
    String libraryPath,
    Iterable<String> entryPaths,
  ) => _catalogWrites.removeLibraryEntriesByPaths(libraryPath, entryPaths);

  @override
  Future<void> clearLibraryExclusions(String libraryPath) =>
      _mutationCoordinator.clearLibraryExclusions(libraryPath);

  @override
  Future<void> restoreLibraryExclusions(LibraryExclusionSnapshot snapshot) =>
      _mutationCoordinator.restoreLibraryExclusions(snapshot);

  Future<LibraryRemovalKind?> removeTrack(String trackPath) =>
      _withScanPaused(() => _mutationCoordinator.removeTrack(trackPath));

  Future<LibraryRemovalKind?> removeFolder(String folderPath) =>
      _withScanPaused(() => _mutationCoordinator.removeFolder(folderPath));

  void setLibraryFolderExcluded(
    String libraryPath,
    String folderPath,
    bool excluded,
  ) => _mutationCoordinator.setLibraryFolderExcluded(
    libraryPath,
    folderPath,
    excluded,
  );

  void setLibraryTrackExcluded(
    String libraryPath,
    String trackPath,
    bool excluded,
  ) => _mutationCoordinator.setLibraryTrackExcluded(
    libraryPath,
    trackPath,
    excluded,
  );

  Future<AudioDetailRenameResult> renameAudioDetailTargetToName(
    AudioDetail detail,
    String targetName, {
    Future<void> Function(String oldPath, String newPath)? onRenamed,
  }) async {
    final result = await _withScanPaused(
      () => _mutationCoordinator.renameAudioDetailTargetToName(
        detail,
        targetName,
      ),
      renamedWork: (result) => result.renamed ? result.detail.target : null,
    );
    if (result.renamed) {
      await onRenamed?.call(
        detail.target.targetPath,
        result.detail.target.targetPath,
      );
    }
    return result;
  }

  Future<void> refreshPreparedWorkFiles(AudioDetailTarget target) async {
    if (!_preparedWorks.isRestored) return;
    await _preparedWorks.refresh(refreshTarget: target);
  }

  Future<String> renameWorkEntryToName({
    required String libraryRootPath,
    required String entryPath,
    required String targetName,
    required bool isMedia,
    required bool isDirectory,
    Future<void> Function(String oldPath, String newPath)? onRenamed,
  }) async {
    final result = await _withScanPaused(
      () => _mutationCoordinator.renameWorkEntryToName(
        libraryRootPath: libraryRootPath,
        entryPath: entryPath,
        targetName: targetName,
        isMedia: isMedia,
        isDirectory: isDirectory,
      ),
      renamedWork: (result) => result.renamed
          ? AudioDetailTarget.libraryRootFolder(libraryRootPath)
          : null,
    );
    if (result.renamed) await onRenamed?.call(entryPath, result.path);
    return result.path;
  }

  Future<T> _withScanPaused<T>(
    Future<T> Function() mutation, {
    AudioDetailTarget? Function(T result)? renamedWork,
  }) async {
    final previous = _pathMutationCompletion;
    final completion = _pathMutationCompletion = Completer<void>();
    try {
      cancelScan();
      // A cancelled scan still owns its batch until rollback has finished.
      await scanIdle;
      await previous?.future;
      if (_disposed) throw StateError('LibraryFacade has been disposed.');
      final revision = structureRevision;
      final result = await mutation();
      if (renamedWork == null) {
        await _preparedWorks.refresh();
      } else if (renamedWork(result) case final target?) {
        await _preparedWorks.refreshAfterRename(target, revision);
      }
      return result;
    } finally {
      if (identical(_pathMutationCompletion, completion)) {
        _pathMutationCompletion = null;
      }
      completion.complete();
    }
  }

  @override
  Future<void> beginLibraryBatch({bool snapshotAllEntries = true}) =>
      _catalogWrites.beginLibraryBatch(snapshotAllEntries: snapshotAllEntries);

  @override
  Future<void> beginStagedLibraryRefresh() =>
      _catalogWrites.beginStagedLibraryRefresh();

  @override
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
  }) => _catalogWrites.applyStagedLibraryRefreshChunk(
    sourceFolderPath: sourceFolderPath,
    libraryRoot: libraryRoot,
    tracks: tracks,
    entryTracks: entryTracks,
    exclusionMatcher: exclusionMatcher,
    entrySnapshot: entrySnapshot,
    folderPaths: folderPaths,
    removeWatchedFolders: removeWatchedFolders,
    addWatchedFolders: addWatchedFolders,
    removeTrackPaths: removeTrackPaths,
    removeEntryPaths: removeEntryPaths,
    persist: persist,
  );

  @override
  Future<void> finishStagedLibraryRefresh({bool commit = true}) =>
      _catalogWrites.finishStagedLibraryRefresh(commit: commit);

  @override
  Future<void> endLibraryBatch() => _catalogWrites.endLibraryBatch();

  @override
  int tryBeginScan({required String source, bool background = false}) {
    if (_disposed ||
        _scanOperationGeneration != 0 ||
        _pathMutationCompletion != null) {
      return 0;
    }
    _service.scanGenerationSeed++;
    final generation = _service.scanGenerationSeed;
    _scanOperationGeneration = generation;
    _scanCompletion = Completer<void>();
    _setScanning(true, background: background);
    _service
      ..scanGeneration = generation
      ..scanCurrentFolder = source
      ..scanStage = FolderScanStage.preparing
      ..scanProcessed = 0
      ..scanTotal = null;
    _syncStateSlice();
    return generation;
  }

  Future<bool> openContainingFolder(String targetPath) =>
      _fileCacheGateway.openContainingFolder(targetPath);

  @override
  void cancelScan() {
    if (!_service.isScanning) return;
    _setScanning(false);
    unawaited(_fileCacheGateway.cancelActiveFolderScan());
  }

  @override
  void finishScan(int generation) {
    if (_scanOperationGeneration != generation) return;
    _scanOperationGeneration = 0;
    if (_service.isScanning) _setScanning(false);
    final completion = _scanCompletion;
    _scanCompletion = null;
    completion?.complete();
  }

  @override
  void setScanProgress({
    String? currentFolder,
    int? foundCount,
    int? duplicateCount,
    int? failureCount,
    int? generation,
    FolderScanStage? stage,
    int? processed,
    int? total,
  }) {
    if (generation != null && generation != _service.scanGeneration) return;
    final nextFolder = currentFolder ?? _service.scanCurrentFolder;
    final nextFoundCount = foundCount ?? _service.scanFoundCount;
    final nextDuplicateCount = duplicateCount ?? _service.scanDuplicateCount;
    final nextFailureCount = failureCount ?? _service.scanFailureCount;
    final nextStage = stage ?? _service.scanStage;
    final nextProcessed = processed ?? _service.scanProcessed;
    final nextTotal = total ?? _service.scanTotal;
    final changed =
        nextFolder != _service.scanCurrentFolder ||
        nextFoundCount != _service.scanFoundCount ||
        nextDuplicateCount != _service.scanDuplicateCount ||
        nextFailureCount != _service.scanFailureCount ||
        nextStage != _service.scanStage ||
        nextProcessed != _service.scanProcessed ||
        nextTotal != _service.scanTotal;
    if (!changed) return;
    _service
      ..scanCurrentFolder = nextFolder
      ..scanFoundCount = nextFoundCount
      ..scanDuplicateCount = nextDuplicateCount
      ..scanFailureCount = nextFailureCount
      ..scanStage = nextStage
      ..scanProcessed = nextProcessed
      ..scanTotal = nextTotal;
    if (_service.isBackgroundScanning) return;
    _scheduleScanProgressSync();
  }

  void _setScanning(bool scanning, {bool background = false}) {
    if (_service.isScanning == scanning &&
        _service.isBackgroundScanning == background) {
      return;
    }
    _service
      ..isScanning = scanning
      ..isBackgroundScanning = scanning && background;
    cancelPendingScanProgressNotification();
    if (scanning) {
      _service
        ..scanCurrentFolder = ''
        ..scanFoundCount = 0
        ..scanDuplicateCount = 0
        ..scanFailureCount = 0
        ..scanStage = FolderScanStage.preparing
        ..scanProcessed = 0
        ..scanTotal = null;
    } else {
      _service
        ..scanGeneration = 0
        ..scanStage = FolderScanStage.idle
        ..scanTotal = null;
    }
    _syncStateSlice();
  }

  void _scheduleScanProgressSync() {
    if (!_service.isScanning) {
      _syncStateSlice();
      return;
    }
    if (_service.scanProgressNotifyTimer != null) return;
    _service.scanProgressNotifyTimer = Timer(
      const Duration(milliseconds: 160),
      () {
        _service.scanProgressNotifyTimer = null;
        if (_service.isScanning) _syncStateSlice();
      },
    );
  }

  CoverArtworkCacheService get coverArtworkCacheService {
    final coverService = _coverArtworkCacheService;
    if (coverService == null) {
      throw StateError('LibraryFacade cover service has not been attached.');
    }
    return coverService;
  }

  void attachCoverArtworkCacheService(
    CoverArtworkCacheService Function() create,
  ) {
    _coverArtworkCacheService ??= create();
  }

  void configureCoverArtworkRuntime({
    required bool Function(String key) isActiveCoverKey,
    required void Function() onActiveCoverChanged,
    bool Function()? preferEmbeddedCover,
  }) {
    _coverArtworkCacheService ??= CoverArtworkCacheService(
      libraryService: _service,
      databaseRepository: databaseRepository,
      audioDetailCacheService: detailCacheService,
      persistRetargetedManualCovers:
          _catalogWrites.persistRetargetedManualCovers,
      isActiveCoverKey: isActiveCoverKey,
      onActiveCoverChanged: onActiveCoverChanged,
      preferEmbeddedCover: preferEmbeddedCover,
    );
  }

  void cancelPendingScanProgressNotification() {
    _service.scanProgressNotifyTimer?.cancel();
    _service.scanProgressNotifyTimer = null;
  }

  void trimMemory() {
    _coverArtworkCacheService?.trimMemory();
    detailCacheService.trimMemory();
    snapshotCacheService.trimMemory();
  }

  void syncPresentationState({bool? isInitialized}) =>
      _syncStateSlice(isInitialized: isInitialized);

  @override
  void updateTrackDuration(String trackPath, Duration duration) =>
      _catalogWrites.updateMissingDuration(
        trackPath,
        duration,
        onPersisted: (track) =>
            _preparedWorks.trackChanged(audioDetailTargetForTrack(track)),
      );

  Future<LibraryTreeSnapshot> ensureCardSnapshot() =>
      snapshotCacheService.cardSnapshot(onCommitted: _syncStateSlice);

  void schedulePostStartupMaintenance() =>
      _startupMaintenanceCoordinator.schedule();

  Future<bool> _waitForContinuousUiIdle(
    Duration quietWindow,
    bool Function() shouldCancel,
  ) async {
    DateTime? idleSince;
    while (!_disposed && !shouldCancel()) {
      if (_background || _interactionPaused || _scanOperationGeneration != 0) {
        idleSince = null;
      } else {
        idleSince ??= DateTime.now();
        if (DateTime.now().difference(idleSince) >= quietWindow) return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 160));
    }
    return false;
  }

  void _syncStateSlice({bool? isInitialized}) {
    final current = _service.slice.state;
    _service.syncSlice(
      isInitialized: isInitialized ?? current.isInitialized,
      detailRevision: detailCacheService.revision,
      treeSnapshotRevision: snapshotCacheService.cardSnapshotRevision,
      categorySnapshotRevision: snapshotCacheService.categorySnapshotRevision,
    );
    _preparedWorks.catalogChanged(
      wasInitialized: current.isInitialized,
      wasScanning: current.isScanning,
    );
  }

  Future<void> dispose() async {
    _disposed = true;
    _service.libraryDerivedGeneration++;
    await _preparedWorks.dispose();
    final pendingPersistence = _persistenceCoordinator.prepareForReset();
    snapshotCacheService.dispose();
    _metadataCoordinator.dispose();
    await _startupMaintenanceCoordinator.dispose();
    await detailCacheService.dispose();
    cancelPendingScanProgressNotification();
    await _coverArtworkCacheService?.dispose();
    await pendingPersistence;
    await _service.dispose();
  }
}
