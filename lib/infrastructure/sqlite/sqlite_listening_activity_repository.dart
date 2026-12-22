import '../../core/media/music_track.dart';
import '../../core/persistence/app_database.dart';
import '../../core/persistence/persistence_records.dart';
import '../../features/player/domain/listening_activity.dart';

final class SqliteListeningActivityRepository
    implements ListeningActivityRepository {
  SqliteListeningActivityRepository({required AppDatabase database})
    : _database = database;
  final AppDatabase _database;

  @override
  Future<bool> importBatch(
    String batchId,
    List<ListeningDayContribution> days,
  ) => _database.importListeningBatch(batchId, [
    for (final day in days)
      ListeningDayRecord(
        date: day.date,
        totalMs: day.totalMs,
        works: [
          for (final work in day.works)
            ListeningWorkRecord(
              workKey: work.workKey,
              track: ListeningHistoryEntry(workKey: work.workKey, track: work.track).snapshot,
              milliseconds: work.milliseconds,
              lastPlayedAtMs: work.lastPlayedAtMs,
            ),
        ],
      ),
  ]);

  @override
  Future<List<ListeningDay>> loadDays() async => [
    for (final row in await _database.loadListeningDays())
      ListeningDay(
        date: DateTime.parse(row['date'] as String),
        duration: Duration(milliseconds: row['milliseconds'] as int),
      ),
  ];

  @override
  Future<Map<String, int>> loadWorkTotalMilliseconds(
    Iterable<String> workKeys,
  ) => _database.loadListeningWorkTotalMilliseconds(workKeys);

  @override
  Future<List<ListeningHistoryEntry>> loadHistory({
    HistoryRange? range,
    ListeningHistoryEntry? after,
    int limit = 40,
  }) async {
    final records = await _database.loadListeningHistoryRecords(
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
      for (final record in records)
        ListeningHistoryEntry(
          workKey: record.workKey,
          track: record.track,
          lastPlayedAt: record.lastPlayedAtMs == 0
              ? null
              : DateTime.fromMillisecondsSinceEpoch(record.lastPlayedAtMs),
          legacyOrder: record.legacyOrder,
        ),
    ];
  }

  @override
  Future<ListeningHistoryEntry?> removeHistoryEntry(String workKey) async {
    final row = await _database.removeListeningHistoryEntry(workKey);
    return row == null ? null : _historyEntry(row);
  }

  @override
  Future<void> restoreHistoryEntry(ListeningHistoryEntry entry) =>
      _database.restoreListeningHistoryEntry(
        _historyRecord(entry),
        legacyOrder: entry.legacyOrder,
      );

  @override
  Future<MusicTrack?> findTrack(String workKey) =>
      _database.findListeningHistoryTrack(workKey);

  @override
  Future<void> seedHistory(List<ListeningHistoryEntry> entries) =>
      _database.seedListeningHistory(entries.map(_historyRecord).toList());
}

ListeningHistoryEntry _historyEntry(Map<String, Object?> row) {
  final playedAtMs = row['last_played_at_ms'] as int;
  return ListeningHistoryEntry(
    workKey: row['work_key'] as String,
    track: AppDatabaseListening.decodeListeningHistoryTrack(row),
    lastPlayedAt: playedAtMs == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(playedAtMs),
    legacyOrder: row['legacy_order'] as int,
  );
}

ListeningWorkRecord _historyRecord(ListeningHistoryEntry entry) =>
    ListeningWorkRecord(
      workKey: entry.workKey,
      track: entry.snapshot,
      milliseconds: 0,
      lastPlayedAtMs: entry.lastPlayedAt?.millisecondsSinceEpoch ?? 0,
    );
