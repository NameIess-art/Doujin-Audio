import '../../../core/media/music_track.dart';
import '../../../core/platform/library_scan_wire_models.dart'
    show FolderScanStage;
import '../domain/library_entry.dart';
import 'audio_detail_repository.dart';
import 'library_state_models.dart';

abstract interface class LibraryCatalogReader {
  List<MusicTrack> get library;
  List<String> get watchedFolders;
  List<String> get watchedLibraries;
  bool get isScanning;
  Future<void> get scanIdle;
  int get scanFoundCount;
  int get scanDuplicateCount;
  int get scanFailureCount;

  MusicTrack? trackByPath(String trackPath);
  List<LibraryEntry> libraryEntriesForLibrary(String libraryPath);
  LibraryEntrySnapshot libraryEntrySnapshotForLibrary(String libraryPath);
  LibraryExclusionMatcher libraryExclusionMatcherForLibrary(String libraryPath);
  LibraryExclusionSnapshot snapshotLibraryExclusions(String libraryPath);
  bool hasLibraryExclusions(String libraryPath);
  bool isLibraryPathExcluded(String libraryPath, String entityPath);
  bool isScanGenerationActive(int generation);
}

abstract interface class LibraryCatalogWriter {
  int tryBeginScan({required String source, bool background = false});
  void cancelScan();
  void finishScan(int generation);
  void setScanProgress({
    String? currentFolder,
    int? foundCount,
    int? duplicateCount,
    int? failureCount,
    int? generation,
    FolderScanStage? stage,
    int? processed,
    int? total,
  });
  Future<void> beginLibraryBatch({bool snapshotAllEntries = true});
  Future<void> endLibraryBatch();
  Future<void> beginStagedLibraryRefresh();
  Future<void> finishStagedLibraryRefresh({bool commit = true});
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
  });
  void addTracks(List<MusicTrack> tracks, {bool persist = true});
  void addOrReplaceTracks(
    List<MusicTrack> tracks, {
    bool persist = true,
    bool mergeExistingState = true,
  });
  void removeTracksByPath(Iterable<String> trackPaths);
  void removeTracksDeletedFromFolder(
    String folderPath,
    Set<String> scannedPaths,
  );
  void removeLibraryEntriesByPaths(
    String libraryPath,
    Iterable<String> entryPaths,
  );
  void removeLibraryEntriesDeletedFromFolder(
    String libraryPath,
    String folderPath,
    Set<String> retainedPaths,
  );
  void recordLibraryEntriesForTracks(
    String libraryPath,
    List<MusicTrack> tracks, {
    Iterable<String> folderPaths = const <String>[],
    bool persist = true,
    LibraryExclusionMatcher? exclusionMatcher,
    LibraryEntrySnapshot? entrySnapshot,
  });
  void addWatchedFolder(String folderPath, {bool notify = true});
  void addWatchedLibrary(String folderPath, {bool notify = true});
  void removeWatchedFolder(String folderPath, {bool notify = true});
  Future<void> clearLibraryExclusions(String libraryPath);
  Future<void> restoreLibraryExclusions(LibraryExclusionSnapshot snapshot);
  Future<void> prefillAudioDetailRjCodeFromText(
    String folderPath,
    String displayName,
  );
  Future<AudioDetailBackupImportResult> importAudioDetailBackups({
    bool onlyMissing = false,
  });
  Future<void> backfillMissingLibraryDurations({
    Future<Duration?> Function(String path)? durationReader,
  });
}

abstract interface class LibraryCatalog
    implements LibraryCatalogReader, LibraryCatalogWriter {}

/// Supported by persistent production catalogs; simple in-memory catalogs do
/// not need a browse index or a preparation lifecycle.
abstract interface class LibraryCatalogPreparation {
  bool get preparesLibraryWorks;

  Future<void> prepareLibraryWorks({
    bool refreshFiles = false,
    bool Function()? isActive,
  });
}
