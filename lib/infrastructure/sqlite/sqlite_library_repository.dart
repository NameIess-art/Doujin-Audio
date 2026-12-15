import '../../core/media/audio_detail.dart';
import '../../core/media/music_track.dart';
import '../../core/media/path_matcher.dart';
import '../../core/persistence/app_database.dart';
import '../../core/persistence/persistence_records.dart';
import '../../core/media/time_segment_label.dart';
import '../../features/library/domain/library_entry.dart';
import '../../features/library/domain/audio_detail_store.dart';
import '../../features/library/domain/library_persistence_repository.dart';
import '../../features/library/domain/library_work_index.dart';
import '../../features/library/domain/library_work_index_store.dart';

class SqliteLibraryRepository
    implements
        LibraryPersistenceRepository,
        LibraryStartupTrackStorage,
        LibraryWorkIndexStore,
        AudioDetailFastQueryStore {
  SqliteLibraryRepository({required AppDatabase database})
    : _database = database;

  final AppDatabase _database;
  Stream<Set<String>> get restoredPlayback => _database.restoredPlayback;

  @override
  Future<void> replaceWorkIndex(
    Iterable<LibraryWorkRecord> works, {
    Iterable<AudioDetailTarget> removedTargets = const [],
    void Function()? checkCurrent,
  }) => _database.replaceLibraryWorkIndex(
    works.map(_workToRecord),
    removedTargets: removedTargets.map(
      (target) => (target.targetType.dbValue, target.targetPath),
    ),
    checkCurrent: checkCurrent,
  );

  @override
  Future<bool> updateWorkCover(
    AudioDetailTarget target, {
    required String coverPath,
    required String? thumbnailPath,
  }) => _database.updateLibraryWorkCover(
    target.targetType.dbValue,
    target.targetPath,
    coverPath: coverPath,
    thumbnailPath: thumbnailPath,
  );

  @override
  Future<LibraryWorkRecord?> loadWorkIndex(
    AudioDetailTarget target, {
    bool includeEntries = true,
  }) async {
    final record = await _database.loadLibraryWorkIndex(
      target.targetType.dbValue,
      target.targetPath,
      includeEntries: includeEntries,
    );
    return record == null ? null : _workFromRecord(record);
  }

  @override
  Future<List<LibraryWorkRecord>> loadWorkCards({
    int offset = 0,
    int? limit,
  }) async => (await _database.loadLibraryWorkCards(
    offset: offset,
    limit: limit,
  )).map(_workFromRecord).toList(growable: false);

  @override
  Future<List<LibraryWorkRecord>> loadWorkCardsForTargets(
    Iterable<AudioDetailTarget> targets,
  ) async => (await _database.loadLibraryWorkCardsForTargets(
    targets.map((target) => (target.targetType.dbValue, target.targetPath)),
  )).map(_workFromRecord).toList(growable: false);

  @override
  Future<int> countWorkCards() => _database.countLibraryWorkCards();

  @override
  Future<List<LibraryWorkRecord>> loadWorkIndexes({
    bool forSearch = false,
  }) async => (await _database.loadLibraryWorkIndexes(
    forSearch: forSearch,
  )).map(_workFromRecord).toList(growable: false);

  @override
  Future<List<LibraryWorkRecord>> loadWorkIndexesForTargets(
    Iterable<AudioDetailTarget> targets,
  ) async => (await _database.loadLibraryWorkIndexesForTargets(
    targets.map((target) => (target.targetType.dbValue, target.targetPath)),
  )).map(_workFromRecord).toList(growable: false);

  @override
  Future<List<LibraryWorkEntry>> loadWorkDirectory(
    AudioDetailTarget target, {
    String parentPath = '',
  }) async => (await _database.loadLibraryWorkDirectory(
    target.targetType.dbValue,
    target.targetPath,
    parentPath: parentPath,
  )).map(_workEntryFromRecord).toList(growable: false);

  @override
  Future<List<LibraryWorkRecord>> loadWorkPreparationStates() async =>
      (await _database.loadLibraryWorkPreparationStates())
          .map(_workFromRecord)
          .toList(growable: false);

  @override
  Future<Set<AudioDetailTarget>?> searchWorkTargets({
    required List<String> requiredTerms,
    required List<String> optionalTerms,
  }) async {
    final matches = await _database.searchLibraryWorkTargets(
      requiredTerms: requiredTerms,
      optionalTerms: optionalTerms,
    );
    if (matches == null) return null;
    return {
      for (final (type, path) in matches)
        AudioDetailTarget(
          targetType: AudioDetailTargetType.fromDbValue(type)!,
          targetPath: path,
        ),
    };
  }

  @override
  Future<void> clearWorkIndex() => _database.clearLibraryWorkIndex();

  @override
  Future<Map<AudioDetailTarget, List<String>>> loadWorkArtifactPaths() async =>
      (await _database.loadLibraryWorkArtifactPaths()).map(
        (target, paths) => MapEntry(
          AudioDetailTarget(
            targetType: AudioDetailTargetType.fromDbValue(target.$1)!,
            targetPath: target.$2,
          ),
          paths,
        ),
      );

  @override
  Future<List<MusicTrack>> loadAllTracks() => _database.loadAllTracks();
  @override
  Future<List<MusicTrack>> loadTrackSummaries() =>
      _database.loadTrackSummaries();
  @override
  Future<List<MusicTrack>> loadStartupTracks() => _database.loadStartupTracks();
  @override
  Future<List<MusicTrack>> loadStartupTracksByPath(Set<String> paths) =>
      _database.loadStartupTracksByPath(paths);
  @override
  Future<MusicTrack?> loadTrackDetail(String path) =>
      _database.loadTrackDetail(path);
  @override
  Future<Map<String, MusicTrack>> loadTrackDetails(Iterable<String> paths) =>
      _database.loadTrackDetails(paths);
  @override
  Future<void> saveAllTracks(List<MusicTrack> tracks) =>
      _database.saveAllTracks(tracks);
  @override
  Future<void> upsertCatalogTracks(List<MusicTrack> tracks) =>
      _database.upsertCatalogTracks(tracks);
  @override
  Future<void> updateTrackDurations(Map<String, Duration> durations) =>
      _database.updateTrackDurations(durations);
  @override
  Future<void> updateTrackManualCoverPaths(Map<String, String> paths) =>
      _database.updateTrackManualCoverPaths(paths);
  @override
  Future<void> commitLibraryBatch({
    required List<MusicTrack> tracks,
    required List<LibraryEntry> entries,
    required Map<String, String> catalogSettings,
    List<String> removedTrackPaths = const <String>[],
    Map<String, List<String>> removedEntryPaths =
        const <String, List<String>>{},
  }) => _database.commitLibraryBatch(
    tracks: tracks,
    entries: entries.map(_entryToRecord),
    catalogSettings: catalogSettings,
    removedTrackPaths: removedTrackPaths,
    removedEntryPaths: removedEntryPaths,
  );
  @override
  Future<void> replaceTrackPaths(Map<String, MusicTrack> replacements) =>
      _database.replaceTrackPaths(replacements);
  @override
  Future<void> insertTracks(List<MusicTrack> tracks) =>
      _database.insertTracks(tracks);
  @override
  Future<void> deleteTracks(List<String> paths) =>
      _database.deleteTracks(paths);
  @override
  Future<int> nextScanGeneration() => _database.nextScanGeneration();
  @override
  Future<void> markTracksScanned(
    List<MusicTrack> tracks, {
    required int generation,
  }) => _database.markTracksScanned(tracks, generation: generation);
  @override
  Future<void> deleteTracksMissingFromGeneration(int generation) =>
      _database.deleteTracksMissingFromGeneration(generation);

  @override
  Future<AudioDetail?> load(AudioDetailTarget target) async {
    final record = await _database.loadAudioDetailRecord(
      targetType: target.targetType.dbValue,
      targetPath: target.targetPath,
    );
    return record == null ? null : _audioDetailFromRecord(record);
  }

  @override
  Future<List<AudioDetail>> loadMany(
    Iterable<AudioDetailTarget> targets,
  ) async => (await _database.loadAudioDetailRecords(
    targets.map((target) => (target.targetType.dbValue, target.targetPath)),
  )).map(_audioDetailFromRecord).toList(growable: false);

  @override
  Future<Map<String, Duration?>> loadDurations(
    Iterable<AudioDetailTarget> targets,
  ) async {
    final rows = await _database.loadAudioDetailDurations(
      targets.map((target) => (target.targetType.dbValue, target.targetPath)),
    );
    if (rows.isEmpty) return const <String, Duration?>{};
    final result = <String, Duration?>{};
    for (final entry in rows.entries) {
      final separator = entry.key.indexOf('\x1F');
      if (separator <= 0) continue;
      final type = entry.key.substring(0, separator);
      final targetPath = entry.key.substring(separator + 1);
      final key = '$type|${PathMatcher.equivalenceKey(targetPath)}';
      result[key] = entry.value > 0
          ? Duration(milliseconds: entry.value)
          : null;
    }
    return result;
  }

  @override
  Future<List<AudioDetail>> loadSearchDetails(
    Iterable<AudioDetailTarget> targets,
  ) async => (await _database.loadAudioDetailSearchRecords(
    targets.map((target) => (target.targetType.dbValue, target.targetPath)),
  )).map(_audioDetailFromRecord).toList(growable: false);

  @override
  Future<List<AudioDetail>> loadByListenStatus(WorkListenStatus status) async =>
      (await _database.loadAudioDetailsByListenStatus(
        status.wireValue,
      )).map(_audioDetailFromRecord).toList(growable: false);
  @override
  Future<void> upsert(AudioDetail detail) =>
      _database.upsertAudioDetailRecord(_audioDetailToRecord(detail));
  @override
  Future<void> upsertMany(Iterable<AudioDetail> details) =>
      _database.upsertAudioDetailRecords(details.map(_audioDetailToRecord));
  @override
  Future<List<TimeSegmentLabel>> loadTimeSegmentLabelsForTarget(
    AudioDetailTarget target,
  ) async =>
      (await _database.loadTimeSegmentLabelsForTarget(
            target.targetPath,
            isFolder: target.isLibraryRootFolder,
          ))
          .map((record) => TimeSegmentLabel.fromRow(record.toRow()))
          .toList(growable: false);

  @override
  Future<void> importDetails(
    Iterable<AudioDetail> details,
    Iterable<TimeSegmentLabel> labels,
  ) => _database.importAudioDetails(
    details.map(_audioDetailToRecord),
    labels.map((label) => TimeSegmentLabelRecord.fromRow(label.toRow())),
  );

  @override
  Future<void> delete(AudioDetailTarget target) =>
      _database.deleteAudioDetailRecord(
        targetType: target.targetType.dbValue,
        targetPath: target.targetPath,
      );

  @override
  Future<void> deleteMany(Iterable<AudioDetailTarget> targets) =>
      _database.deleteAudioDetailRecords(
        targets.map((target) => (target.targetType.dbValue, target.targetPath)),
      );
  @override
  Future<String?> loadAppSetting(String key) => _database.loadAppSetting(key);

  @override
  Future<Map<String, String?>> loadAppSettings(List<String> keys) =>
      _database.loadAppSettings(keys);
  @override
  Future<void> saveAppSetting(String key, String? value) =>
      _database.saveAppSetting(key, value);

  @override
  Future<Iterable<LibraryEntry>> loadAllLibraryEntries() async {
    final records = await _database.loadAllLibraryEntries();
    return records.map(_entryFromRecord);
  }

  @override
  Future<List<LibraryEntry>> loadLibraryEntries(String libraryPath) async =>
      (await _database.loadLibraryEntries(
        libraryPath,
      )).map(_entryFromRecord).toList(growable: false);
  @override
  Future<void> upsertLibraryEntries(
    List<LibraryEntry> entries, {
    int? scanGeneration,
  }) => _database.upsertLibraryEntries(
    entries.map(_entryToRecord),
    scanGeneration: scanGeneration,
  );
  @override
  Future<int> nextLibraryEntryScanGeneration(String libraryPath) =>
      _database.nextLibraryEntryScanGeneration(libraryPath);
  @override
  Future<void> deleteLibraryEntriesForLibrary(String libraryPath) =>
      _database.deleteLibraryEntriesForLibrary(libraryPath);
  @override
  Future<void> deleteLibraryEntries(
    String libraryPath,
    Iterable<String> paths,
  ) => _database.deleteLibraryEntries(libraryPath, paths);
  @override
  Future<void> setLibraryEntriesState(
    String libraryPath,
    Iterable<String> entryPaths,
    LibraryEntryState state,
  ) => _database.setLibraryEntriesState(libraryPath, entryPaths, state.dbValue);
  @override
  Future<void> retargetTimeSegmentLabels({
    required String oldTrackKey,
    required String newTrackKey,
  }) => _database.retargetTimeSegmentLabels(
    oldTrackKey: oldTrackKey,
    newTrackKey: newTrackKey,
  );
  @override
  Future<void> retargetTimeSegmentLabelsWithinPath({
    required String oldRoot,
    required String newRoot,
  }) => _database.retargetTimeSegmentLabelsWithinPath(
    oldRoot: oldRoot,
    newRoot: newRoot,
  );
}

LibraryWorkIndexRecord _workToRecord(LibraryWorkRecord work) =>
    LibraryWorkIndexRecord(
      targetType: work.target.targetType.dbValue,
      targetPath: work.target.targetPath,
      sourceRoot: work.sourceRoot,
      title: work.title,
      trackCount: work.trackCount,
      durationMs: work.durationMs,
      hasSubtitle: work.hasSubtitle,
      sourceFingerprint: work.sourceFingerprint,
      coverPath: work.coverPath,
      thumbnailPath: work.thumbnailPath,
      preparationVersion: work.preparationVersion,
      generation: work.generation,
      entries: [
        for (final entry in work.entries)
          LibraryWorkEntryRecord(
            sourcePath: entry.sourcePath,
            relativePath: entry.relativePath,
            parentPath: entry.parentPath,
            name: entry.name,
            kind: entry.kind.name,
            sizeBytes: entry.sizeBytes,
            modifiedAtMs: entry.modifiedAtMs,
            sortOrder: entry.sortOrder,
            thumbnailPath: entry.thumbnailPath,
            displayPath: entry.displayPath,
            durationMs: entry.durationMs,
          ),
      ],
    );

LibraryWorkRecord _workFromRecord(LibraryWorkIndexRecord work) =>
    LibraryWorkRecord(
      target: AudioDetailTarget(
        targetType: AudioDetailTargetType.fromDbValue(work.targetType)!,
        targetPath: work.targetPath,
      ),
      sourceRoot: work.sourceRoot,
      title: work.title,
      trackCount: work.trackCount,
      durationMs: work.durationMs,
      hasSubtitle: work.hasSubtitle,
      sourceFingerprint: work.sourceFingerprint,
      coverPath: work.coverPath,
      thumbnailPath: work.thumbnailPath,
      preparationVersion: work.preparationVersion,
      generation: work.generation,
      entries: work.entries.map(_workEntryFromRecord).toList(growable: false),
      detail: work.detail == null ? null : _audioDetailFromRecord(work.detail!),
      firstTrack: work.firstTrack,
      addedAtMs: work.addedAtMs,
      lastPlayedAtMs: work.lastPlayedAtMs,
    );

LibraryWorkEntry _workEntryFromRecord(LibraryWorkEntryRecord entry) =>
    LibraryWorkEntry(
      sourcePath: entry.sourcePath,
      relativePath: entry.relativePath,
      parentPath: entry.parentPath,
      name: entry.name,
      kind: LibraryWorkEntryKind.values.byName(entry.kind),
      sizeBytes: entry.sizeBytes,
      modifiedAtMs: entry.modifiedAtMs,
      sortOrder: entry.sortOrder,
      thumbnailPath: entry.thumbnailPath,
      displayPath: entry.displayPath,
      durationMs: entry.durationMs,
    );

LibraryEntryRecord _entryToRecord(LibraryEntry entry) => LibraryEntryRecord(
  libraryPath: entry.libraryPath,
  path: entry.path,
  kind: entry.kind.dbValue,
  state: entry.state.dbValue,
  parentPath: entry.parentPath,
  displayName: entry.displayName,
  groupKey: entry.groupKey,
  groupTitle: entry.groupTitle,
  groupSubtitle: entry.groupSubtitle,
  isSingle: entry.isSingle,
  isVideo: entry.isVideo,
  scannedAt: entry.scannedAt,
  fileSizeBytes: entry.fileSizeBytes,
  modifiedAt: entry.modifiedAt,
);

LibraryEntry _entryFromRecord(LibraryEntryRecord record) => LibraryEntry(
  libraryPath: record.libraryPath,
  path: record.path,
  kind: LibraryEntryKind.fromDbValue(record.kind),
  state: LibraryEntryState.fromDbValue(record.state),
  parentPath: record.parentPath,
  displayName: record.displayName,
  groupKey: record.groupKey,
  groupTitle: record.groupTitle,
  groupSubtitle: record.groupSubtitle,
  isSingle: record.isSingle,
  isVideo: record.isVideo,
  scannedAt: record.scannedAt,
  fileSizeBytes: record.fileSizeBytes,
  modifiedAt: record.modifiedAt,
);

AudioDetailRecord _audioDetailToRecord(AudioDetail detail) => AudioDetailRecord(
  targetType: detail.target.targetType.dbValue,
  targetPath: detail.target.targetPath,
  rjCode: detail.rjCode,
  workTitle: detail.workTitle,
  circleName: detail.circleName,
  voiceActors: detail.voiceActors,
  tags: detail.tags,
  cardCoverPath: detail.cardCoverPath,
  cardCoverSelected: detail.cardCoverSelected,
  releaseDate: detail.releaseDate,
  duration: detail.duration,
  salesCount: detail.salesCount,
  rating: detail.rating,
  listenStatus: detail.listenStatus?.wireValue,
  userRating: detail.userRating,
  reviewText: detail.reviewText,
  reviewUpdatedAt: detail.reviewUpdatedAt,
  createdAt: detail.createdAt,
  updatedAt: detail.updatedAt,
);

AudioDetail _audioDetailFromRecord(AudioDetailRecord record) => AudioDetail(
  target: AudioDetailTarget(
    targetType: AudioDetailTargetType.fromDbValue(record.targetType)!,
    targetPath: record.targetPath,
  ),
  rjCode: record.rjCode,
  workTitle: record.workTitle,
  circleName: record.circleName,
  voiceActors: record.voiceActors,
  tags: record.tags,
  cardCoverPath: record.cardCoverPath,
  cardCoverSelected: record.cardCoverSelected,
  releaseDate: record.releaseDate,
  duration: record.duration,
  salesCount: record.salesCount,
  rating: record.rating,
  listenStatus: WorkListenStatus.tryFromWireValue(record.listenStatus),
  userRating: record.userRating,
  reviewText: record.reviewText,
  reviewUpdatedAt: record.reviewUpdatedAt,
  createdAt: record.createdAt,
  updatedAt: record.updatedAt,
);
