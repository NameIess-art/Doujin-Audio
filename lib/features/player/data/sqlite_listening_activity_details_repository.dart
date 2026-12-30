import '../../../core/persistence/app_database.dart';
import '../domain/listening_activity.dart';

final class SqliteListeningActivityDetailsRepository
    implements ListeningActivityDetailsRepository {
  const SqliteListeningActivityDetailsRepository(this._database);
  final AppDatabase _database;

  @override
  Future<List<ListeningWorkDuration>> loadWorkDurationsForDate(
    DateTime date,
  ) async => [
    for (final row in await _database.loadWorkDurationsForDate(date))
      (
        entry: ListeningHistoryEntry(workKey: row.workKey, track: row.track),
        duration: Duration(milliseconds: row.milliseconds),
      ),
  ];

  @override
  Future<List<ListeningWorkDuration>> loadWorkDurationsInRange({
    DateTime? start,
    DateTime? endExclusive,
  }) async => [
    for (final row in await _database.loadWorkDurationsInRange(
      start: start,
      endExclusive: endExclusive,
    ))
      (
        entry: ListeningHistoryEntry(workKey: row.workKey, track: row.track),
        duration: Duration(milliseconds: row.milliseconds),
      ),
  ];

  @override
  Future<List<ListeningHistoryEntry>> searchHistory(
    String keyword, {
    HistoryRange? range,
    ListeningHistoryEntry? after,
    required int limit,
  }) async {
    final rows = await _database.loadListeningHistoryRecords(
      keyword: keyword,
      start: range?.start.millisecondsSinceEpoch,
      end: range?.endExclusive.millisecondsSinceEpoch,
      after: after == null
          ? null
          : (
              after.lastPlayedAt?.millisecondsSinceEpoch ?? 0,
              after.legacyOrder,
              after.workKey,
            ),
      limit: limit,
    );
    return [
      for (final row in rows)
        ListeningHistoryEntry(
          workKey: row.workKey,
          track: row.track,
          lastPlayedAt: row.lastPlayedAtMs == 0
              ? null
              : DateTime.fromMillisecondsSinceEpoch(row.lastPlayedAtMs),
          legacyOrder: row.legacyOrder,
        ),
    ];
  }

  @override
  Future<double?> loadOtherDeviceShare() => _database.loadOtherDeviceShare();

  @override
  Future<void> removeHistoryEntries(Set<String>? keys) =>
      _database.removeListeningHistoryEntries(keys);
}
