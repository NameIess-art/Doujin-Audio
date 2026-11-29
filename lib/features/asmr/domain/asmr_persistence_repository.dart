import 'package:meta/meta.dart';

import '../../../core/media/music_track.dart';
import 'asmr_models.dart';

abstract interface class AsmrPersistenceRepository {
  Future<List<String>> loadVisibleCategoryNames();
  Future<void> saveVisibleCategoryNames(List<String> categories);
  Future<String?> loadSetting(String key);
  Future<Map<String, String?>> loadSettings(List<String> keys);
  Future<void> saveSetting(String key, String? value);
  Future<void> saveSettings(Map<String, String> values);
  Future<List<AsmrWork>> loadWorkList(String listType);
  Future<void> saveWorkList(String listType, List<AsmrWork> works);
  Future<List<AsmrSyncOperation>> loadSyncOperations({String? accountKey});
  Future<void> saveSyncOperations(
    List<AsmrSyncOperation> operations, {
    String accountKey = '',
  });
  Future<void> saveHistoryState({
    required AsmrWork work,
    required List<String> historyWorkKeys,
    AsmrSyncOperation? operation,
    String accountKey = '',
  });
  Future<List<int>> loadAccountHistory(String accountKey);
  Future<void> saveFavoriteState({
    required List<AsmrWork> works,
    required bool favorite,
    required List<AsmrSyncOperation> operations,
    String accountKey = '',
  });
  Future<void> saveReviewState({
    required AsmrWork work,
    required bool favorite,
    required bool reviewed,
    AsmrSyncOperation? operation,
    String accountKey = '',
  });
  Future<void> saveAccountSyncState({
    required List<AsmrWork> favoriteWorks,
    required List<AsmrWork> historyWorks,
    required List<AsmrSyncOperation> operations,
    List<AsmrWork> reviewedWorks = const <AsmrWork>[],
    String accountKey = '',
  });
  Future<List<MusicTrack>> loadTracksForRecommendations();
  @visibleForTesting
  Future<void> clearForTest();
}
