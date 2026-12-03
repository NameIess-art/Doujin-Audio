import '../../../core/media/music_track.dart';
import 'library_entry.dart';

/// Optional exact-path lookup before rebuilding the in-memory catalog.
abstract interface class LibraryStartupTrackStorage {
  Future<List<MusicTrack>> loadStartupTracksByPath(Set<String> paths);
}

abstract interface class LibraryPersistenceRepository {
  Future<List<MusicTrack>> loadAllTracks();
  Future<List<MusicTrack>> loadTrackSummaries();
  Future<List<MusicTrack>> loadStartupTracks();
  Future<MusicTrack?> loadTrackDetail(String path);
  Future<Map<String, MusicTrack>> loadTrackDetails(Iterable<String> paths);

  /// Replaces the library from complete authoritative records.
  Future<void> saveAllTracks(List<MusicTrack> tracks);

  /// Initializes new records and updates only catalog/scan fields on existing ones.
  Future<void> upsertCatalogTracks(List<MusicTrack> tracks);
  Future<void> updateTrackDurations(Map<String, Duration> durations);
  Future<void> updateTrackManualCoverPaths(Map<String, String> paths);
  Future<void> commitLibraryBatch({
    required List<MusicTrack> tracks,
    required List<LibraryEntry> entries,
    required Map<String, String> catalogSettings,
    List<String> removedTrackPaths = const <String>[],
    Map<String, List<String>> removedEntryPaths =
        const <String, List<String>>{},
  });
  Future<void> replaceTrackPaths(Map<String, MusicTrack> replacements);

  /// Complete record replacement; omitted tags/metadata explicitly clear them.
  Future<void> insertTracks(List<MusicTrack> tracks);
  Future<void> deleteTracks(List<String> paths);
  Future<int> nextScanGeneration();
  Future<void> markTracksScanned(
    List<MusicTrack> tracks, {
    required int generation,
  });
  Future<void> deleteTracksMissingFromGeneration(int generation);

  Future<String?> loadAppSetting(String key);
  Future<Map<String, String?>> loadAppSettings(List<String> keys);
  Future<void> saveAppSetting(String key, String? value);

  /// The startup snapshot worker materializes this iterable, including mapping.
  Future<Iterable<LibraryEntry>> loadAllLibraryEntries();
  Future<List<LibraryEntry>> loadLibraryEntries(String libraryPath);
  Future<void> upsertLibraryEntries(
    List<LibraryEntry> entries, {
    int? scanGeneration,
  });
  Future<int> nextLibraryEntryScanGeneration(String libraryPath);
  Future<void> deleteLibraryEntriesForLibrary(String libraryPath);
  Future<void> deleteLibraryEntries(String libraryPath, Iterable<String> paths);
  Future<void> setLibraryEntriesState(
    String libraryPath,
    Iterable<String> entryPaths,
    LibraryEntryState state,
  );

  Future<void> retargetTimeSegmentLabels({
    required String oldTrackKey,
    required String newTrackKey,
  });
  Future<void> retargetTimeSegmentLabelsWithinPath({
    required String oldRoot,
    required String newRoot,
  });
}
