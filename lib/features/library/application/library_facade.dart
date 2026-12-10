import 'dart:async';
import 'dart:collection';

import '../../../core/app_language.dart';
import '../../../core/logging/app_log_service.dart';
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
import '../domain/audio_library_category.dart';
import '../domain/audio_detail_store.dart';
import '../domain/library_node.dart';
import '../domain/library_entry.dart';
import '../domain/library_persistence_repository.dart';
import 'library_state_models.dart';
import 'library_work_index_coordinator.dart';
import 'library_work_preparation_service.dart';
import 'work_text_service.dart';
import 'library_prepared_projection.dart';
import '../domain/library_work_index.dart';
import '../domain/library_work_index_store.dart';

export 'library_mutation_coordinator.dart'
    show
        AudioDetailRenameException,
        AudioDetailRenameResult,
        LibraryRemovalKind;

part 'library_facade_work_index.dart';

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
        onCoverSaved: _refreshPreparedCover,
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
  LibraryWorkIndexCoordinator? _workIndex;
  StreamSubscription<AudioDetailCacheChange>? _workDetailSubscription;
  WorkTextService? _preparationTexts;
  int _observedWorkStructure = -1;
  bool _preparingWorks = false;
  final _preparedChanges = StreamController<int>.broadcast();
  final _preparedContentChanges = StreamController<int>.broadcast();
  StreamSubscription<int>? _workIndexSubscription;
  StreamSubscription<int>? _workIndexContentSubscription;
  List<LibraryWorkRecord>? _preparedNodeHeaders;
  final Map<AudioDetailTarget, (LibraryWorkRecord, LibraryNode)>
  _preparedNodesByTarget = {};
  List<LibraryNode> _preparedNodes = const [];
  Future<List<LibraryNode>>? _preparedTree;
  int _preparedTreeRevision = -1;
  AudioLibraryCategorySnapshot? _preparedCategory;
  (int, int, int)? _preparedCategoryRevision;
  Set<String>? _preparedCategoryPendingDetails;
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

  int _playbackTimeRevision = 0;
  int get playbackTimeRevision => _playbackTimeRevision;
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
      ? _preparedCategorySnapshot()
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
      _restoreWorkIndex(),
    ).wait;
    if (_disposed || generation != _service.libraryDerivedGeneration) return;

    _service
      ..groupOrder.clear()
      ..groupOrder.addAll(persisted.groupOrder)
      ..groupOrderSet.clear()
      ..groupOrderSet.addAll(persisted.groupOrder)
      ..replaceWatchedFolders(persisted.watchedFolders)
      ..watchedLibraries.clear()
      ..watchedLibraries.addAll(persisted.watchedLibraries)
      ..libraryEntriesByLibrary = persisted.entriesByLibrary
      ..excludedLibraryFolders.clear()
      ..excludedLibraryFolders.addAll(persisted.folderExclusions)
      ..excludedLibraryTracks.clear()
      ..excludedLibraryTracks.addAll(persisted.trackExclusions)
      ..invalidateExclusionMatchers();

    _catalogWrites.applyDerivedSnapshot(persisted.derived);
    // Startup caches shallow cards; nested trees stay lazy until requested.
    _syncStateSlice(isInitialized: true);
    _scheduleInitialWorkPreparation();
  }

  Future<void> prepareForPersistedStateReset() async {
    _metadataCoordinator.prepareForReset();
    cancelScan();
    await waitForScanAvailability();
    await _workIndex?.reset();
    await _startupMaintenanceCoordinator.cancelAndWait();
    await _catalogWrites.flushPendingBatches();
    await _persistenceCoordinator.prepareForReset();
    await detailCacheService.suspendAndWait();
  }

  Future<void> flushPendingPersistence() async {
    await _pathMutationCompletion?.future;
    await _catalogWrites.flushPendingBatches();
    await _persistenceCoordinator.flush();
    await detailCacheService.waitForPendingOperations();
    await _workIndex?.flush();
  }

  Future<void> resetPersistedState() async {
    _service.libraryDerivedGeneration++;
    await prepareForPersistedStateReset();
    cancelPendingScanProgressNotification();
    _catalogWrites.resetPersistedState();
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
      ..scanFoundCount = 0
      ..scanDuplicateCount = 0
      ..scanFailureCount = 0
      ..markStructureChanged();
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
    if (hasPreparedWorkIndex) return _loadPreparedTree();
    final snapshot = await snapshotCacheService.treeSnapshot(
      onCommitted: _syncStateSlice,
    );
    return snapshot.tree;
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
      final snapshot = _preparedCategorySnapshot();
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

  @override
  bool get preparesLibraryWorks => supportsPreparedWorkIndex;

  @override
  Future<void> prepareLibraryWorks({
    bool refreshFiles = false,
    bool Function()? isActive,
  }) async {
    if (_workIndex == null || _coverArtworkCacheService == null) return;
    await _startupMaintenanceCoordinator.cancelAndWait();
    await scanIdle;
    if (_disposed || !(isActive?.call() ?? true)) return;
    final generation = tryBeginScan(source: 'prepare_library');
    if (generation == 0) {
      throw StateError('Library preparation requires the catalog scan lease.');
    }
    bool current() =>
        isScanGenerationActive(generation) && (isActive?.call() ?? true);
    _preparingWorks = true;
    try {
      setScanProgress(stage: FolderScanStage.preparingWorks);
      await _metadataCoordinator.backfillMissingDurations(
        waitForIdle: () async => current(),
      );
      if (!current()) throw const AudioDetailOperationCancelled();
      await _refreshPreparedWorks(
        refreshFiles: refreshFiles,
        isActive: current,
      );
    } finally {
      _preparingWorks = false;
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
    _replaceTrackInIndexes(updated);
    if (updatePlayedAt) {
      _workIndex?.updatePlaybackTime(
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
        _replaceTrackInIndexes(track);
        _workIndex?.updatePlaybackTime(audioDetailTargetForTrack(track), track);
        _markPreparedTrackChanged(track);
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

  bool isLibraryTrack(String trackPath) =>
      _mutationCoordinator.libraryRootForTrack(trackPath) != null;

  void setInteractionPaused(bool paused) {
    if (_interactionPaused == paused) return;
    _interactionPaused = paused;
  }

  void setBackgroundMode(bool value) {
    _background = value;
  }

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
    // The editor may open while a scan still owns a staged catalog batch.
    // Its completion requests another disk snapshot after releasing that lease.
    if (_scanOperationGeneration != 0 || _pathMutationCompletion != null) {
      return retainedFolders;
    }
    final retainedIndex = PathMembershipIndex(retainedFolders);
    final completion = _pathMutationCompletion = Completer<void>();
    unawaited(() async {
      try {
        await _catalogWrites.beginLibraryBatch(snapshotAllEntries: false);
        _catalogWrites.rememberBatchEntriesForLibrary(root);
        for (final folder in _service.childFoldersForLibrary(root)) {
          if (PathMatcher.equalsNormalized(folder, root)) continue;
          final canonical = organizer.canonicalLibraryFolderPath(root, folder);
          if (!retainedIndex.containsEquivalent(canonical)) {
            _catalogWrites.removeWatchedFolder(folder, notify: false);
          }
        }
        _catalogWrites.removeTracksDeletedFromFolder(
          root,
          snapshot.audioFilePathSet,
        );
        _catalogWrites.removeLibraryEntriesDeletedFromFolder(root, root, {
          ...snapshot.audioFilePaths,
          ...retainedFolders,
        });
        await _catalogWrites.endLibraryBatch();
      } catch (error, stackTrace) {
        AppLogService.error(
          'library_disk_snapshot_reconcile_failed',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        if (identical(_pathMutationCompletion, completion)) {
          _pathMutationCompletion = null;
        }
        completion.complete();
      }
    }());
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

  void configurePersistence({required bool enabled}) {
    _persistenceCoordinator.configure(enabled: enabled);
  }

  void attachTrackRemovalHandler(
    void Function(List<String> removedPaths) handler,
  ) {
    _catalogWrites.attachTrackRemovalHandler(handler);
  }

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
        await _refreshPreparedWorks();
      } else if (renamedWork(result) case final target?) {
        await _refreshAfterRename(target, revision);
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
      persistRetargetedManualCovers: _persistRetargetedManualCovers,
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

  void syncPresentationState({bool? isInitialized}) {
    _syncStateSlice(isInitialized: isInitialized);
  }

  @override
  void updateTrackDuration(String trackPath, Duration duration) {
    final currentTrack = _service.libraryByPath[trackPath];
    if (currentTrack == null ||
        currentTrack.duration > Duration.zero ||
        duration <= Duration.zero) {
      return;
    }
    final updatedTrack = currentTrack.copyWith(duration: duration);
    _replaceTrackInIndexes(updatedTrack);
    if (_persistenceCoordinator.enabled) {
      unawaited(
        databaseRepository
            .updateTrackDurations({currentTrack.path: duration})
            .then((_) {
              _markPreparedTrackChanged(updatedTrack);
            }),
      );
    }
  }

  void _replaceTrackInIndexes(MusicTrack updated) {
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

  Future<void> _persistRetargetedManualCovers(
    List<({MusicTrack original, String savedPath})> tracks,
  ) async {
    final updated = <MusicTrack>[
      for (final selection in tracks)
        if (_service.libraryByPath[selection.original.path] case final current?)
          if (current.manualCoverPath == selection.original.manualCoverPath)
            current.copyWith(manualCoverPath: selection.savedPath),
    ];
    _catalogWrites.addOrReplaceTracks(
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

  Future<LibraryTreeSnapshot> ensureCardSnapshot() {
    return snapshotCacheService.cardSnapshot(onCommitted: _syncStateSlice);
  }

  void schedulePostStartupMaintenance() {
    _startupMaintenanceCoordinator.schedule();
  }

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
    if (!_disposed &&
        current.isInitialized &&
        !current.isScanning &&
        !_preparingWorks &&
        _pathMutationCompletion == null &&
        !_service.isScanning &&
        _observedWorkStructure != _service.structureRevision) {
      _observedWorkStructure = _service.structureRevision;
      _workIndex?.schedule();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _service.libraryDerivedGeneration++;
    await _workDetailSubscription?.cancel();
    await _workIndex?.dispose();
    await _workIndexSubscription?.cancel();
    await _workIndexContentSubscription?.cancel();
    // Offstage Riverpod consumers can pause this UI-only stream. Their done
    // delivery must not hold up persistence and the remaining shutdown work.
    unawaited(_preparedChanges.close());
    unawaited(_preparedContentChanges.close());
    await _preparationTexts?.dispose();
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
