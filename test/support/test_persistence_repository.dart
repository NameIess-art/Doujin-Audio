import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_persistence_repository.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/features/player/domain/time_segment_label.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_playback_repository.dart';

/// Shared SQLite fixture for tests that exercise more than one feature port.
class TestPersistenceRepository extends SqliteLibraryRepository
    implements PlaybackPersistenceRepository, AsmrPersistenceRepository {
  TestPersistenceRepository({AppDatabase? database})
    : this._(database ?? AppDatabase.instance);

  TestPersistenceRepository._(AppDatabase database)
    : _database = database,
      _playback = SqlitePlaybackRepository(database: database),
      _asmr = SqliteAsmrRepository(database: database),
      super(database: database);

  final SqlitePlaybackRepository _playback;
  final AppDatabase _database;
  final SqliteAsmrRepository _asmr;
  Future<void> Function()? beforeTimeSegmentLabelUpsert;
  Future<List<TimeSegmentLabel>> Function(String)? timeSegmentLabelLoader;

  /// Test seeding supplies complete records, unlike production catalog writes.
  Future<void> upsertTracks(List<MusicTrack> tracks) =>
      _database.upsertTracks(tracks);

  @override
  Future<Map<String, String?>> loadAppSettings(List<String> keys) async {
    final values = await Future.wait(keys.map(loadAppSetting));
    return {
      for (var index = 0; index < keys.length; index++)
        keys[index]: values[index],
    };
  }

  @override
  Future<void> updateTrackPlaybackHistory(List<MusicTrack> tracks) =>
      _playback.updateTrackPlaybackHistory(tracks);

  @override
  Future<List<PersistedPlaybackSession>> loadAllSessions() =>
      _playback.loadAllSessions();
  Future<void> seedSessions(List<PersistedPlaybackSession> sessions) async {
    final previous = await _playback.loadAllSessions();
    await _playback.deleteSessions(
      previous.map((session) => session.id).toList(),
    );
    for (final session in sessions) {
      await _playback.upsertSession(session);
    }
  }

  @override
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  }) => _playback.upsertSession(
    session,
    includeQueue: includeQueue,
    includeEffects: includeEffects,
    queueEntryPositions: queueEntryPositions,
  );
  @override
  Future<void> deleteSessions(List<String> sessionIds) =>
      _playback.deleteSessions(sessionIds);
  @override
  Future<void> updateSessionOrder(List<String> sessionIds) =>
      _playback.updateSessionOrder(sessionIds);
  @override
  Future<void> upsertSessionPlaybackStates(
    List<PersistedPlaybackSession> sessions,
  ) => _playback.upsertSessionPlaybackStates(sessions);
  @override
  Future<List<TimeSegmentLabel>> loadTimeSegmentLabels(String trackKey) =>
      timeSegmentLabelLoader?.call(trackKey) ??
      _playback.loadTimeSegmentLabels(trackKey);

  @override
  Future<void> upsertTimeSegmentLabel(TimeSegmentLabel label) async {
    await beforeTimeSegmentLabelUpsert?.call();
    await _playback.upsertTimeSegmentLabel(label);
  }

  @override
  Future<void> deleteTimeSegmentLabel(String id) =>
      _playback.deleteTimeSegmentLabel(id);

  @override
  Future<List<String>> loadVisibleCategoryNames() =>
      _asmr.loadVisibleCategoryNames();
  @override
  Future<void> saveVisibleCategoryNames(List<String> categories) =>
      _asmr.saveVisibleCategoryNames(categories);
  @override
  Future<String?> loadSetting(String key) => _asmr.loadSetting(key);
  @override
  Future<Map<String, String?>> loadSettings(List<String> keys) =>
      _asmr.loadSettings(keys);
  @override
  Future<void> saveSetting(String key, String? value) =>
      _asmr.saveSetting(key, value);
  @override
  Future<void> saveSettings(Map<String, String> values) =>
      _asmr.saveSettings(values);
  @override
  Future<List<AsmrWork>> loadWorkList(String listType) =>
      _asmr.loadWorkList(listType);
  @override
  Future<void> saveWorkList(String listType, List<AsmrWork> works) =>
      _asmr.saveWorkList(listType, works);
  @override
  Future<List<AsmrSyncOperation>> loadSyncOperations({String? accountKey}) =>
      _asmr.loadSyncOperations(accountKey: accountKey);
  @override
  Future<void> saveSyncOperations(
    List<AsmrSyncOperation> operations, {
    String accountKey = '',
  }) => _asmr.saveSyncOperations(operations, accountKey: accountKey);
  @override
  Future<void> saveHistoryState({
    required AsmrWork work,
    required List<String> historyWorkKeys,
    AsmrSyncOperation? operation,
    String accountKey = '',
  }) => _asmr.saveHistoryState(
    work: work,
    historyWorkKeys: historyWorkKeys,
    operation: operation,
    accountKey: accountKey,
  );
  @override
  Future<List<int>> loadAccountHistory(String accountKey) =>
      _asmr.loadAccountHistory(accountKey);
  @override
  Future<void> saveFavoriteState({
    required List<AsmrWork> works,
    required bool favorite,
    required List<AsmrSyncOperation> operations,
    String accountKey = '',
  }) => _asmr.saveFavoriteState(
    works: works,
    favorite: favorite,
    operations: operations,
    accountKey: accountKey,
  );
  @override
  Future<void> saveReviewState({
    required AsmrWork work,
    required bool favorite,
    required bool reviewed,
    AsmrSyncOperation? operation,
    String accountKey = '',
  }) => _asmr.saveReviewState(
    work: work,
    favorite: favorite,
    reviewed: reviewed,
    operation: operation,
    accountKey: accountKey,
  );
  @override
  Future<void> saveAccountSyncState({
    required List<AsmrWork> favoriteWorks,
    required List<AsmrWork> historyWorks,
    required List<AsmrSyncOperation> operations,
    List<AsmrWork> reviewedWorks = const <AsmrWork>[],
    String accountKey = '',
  }) => _asmr.saveAccountSyncState(
    favoriteWorks: favoriteWorks,
    historyWorks: historyWorks,
    operations: operations,
    reviewedWorks: reviewedWorks,
    accountKey: accountKey,
  );
  @override
  Future<List<MusicTrack>> loadTracksForRecommendations() =>
      _asmr.loadTracksForRecommendations();
  @override
  Future<void> clearForTest() => _asmr.clearForTest();
}
