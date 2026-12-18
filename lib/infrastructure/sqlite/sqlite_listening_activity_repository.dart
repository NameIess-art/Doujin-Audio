import 'dart:convert';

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
              track: work.track,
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
    final rows = await _database.loadListeningHistory(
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
    return _decodeHistoryEntries(rows);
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
  Future<MusicTrack?> findTrack(String workKey) async {
    final row = await _database.findListeningTrack(workKey);
    return row == null ? null : _track(row);
  }

  @override
  Future<void> seedHistory(List<ListeningHistoryEntry> entries) =>
      _database.seedListeningHistory(entries.map(_historyRecord).toList());
}

List<ListeningHistoryEntry> _decodeHistoryEntries(
  List<Map<String, Object?>> rows,
) => [for (final row in rows) _historyEntry(row)];

ListeningHistoryEntry _historyEntry(Map<String, Object?> row) {
  final playedAtMs = row['last_played_at_ms'] as int;
  return ListeningHistoryEntry(
    workKey: row['work_key'] as String,
    track: _track(row),
    lastPlayedAt: playedAtMs == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(playedAtMs),
    legacyOrder: row['legacy_order'] as int,
  );
}

ListeningWorkRecord _historyRecord(ListeningHistoryEntry entry) =>
    ListeningWorkRecord(
      workKey: entry.workKey,
      track: entry.track,
      milliseconds: 0,
      lastPlayedAtMs: entry.lastPlayedAt?.millisecondsSinceEpoch ?? 0,
    );

MusicTrack _track(Map<String, Object?> row) {
  final rawExtras = row['extras_json'] as String?;
  final extras = rawExtras != null && rawExtras.isNotEmpty
      ? Map<String, dynamic>.from(jsonDecode(rawExtras) as Map)
      : null;
  final rawRemoteMetadata = extras?['remoteMetadata'];
  return MusicTrack(
    path: row['track_path'] as String? ?? '',
    displayName: row['display_name'] as String? ?? '',
    groupKey: row['group_key'] as String? ?? '',
    groupTitle: row['group_title'] as String? ?? '',
    groupSubtitle: row['group_subtitle'] as String? ?? '',
    isSingle: (row['is_single'] as num?)?.toInt() == 1,
    isVideo: (row['is_video'] as num?)?.toInt() == 1,
    duration: Duration(
      milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0,
    ),
    remoteCoverUrl: row['remote_cover_url'] as String?,
    coverCachePath: row['cover_cache_path'] as String?,
    manualCoverPath: row['manual_cover_path'] as String?,
    remoteMetadataKind: row['remote_metadata_kind'] as String?,
    tags: extras == null
        ? const <String>[]
        : (extras['tags'] as List?)?.whereType<String>().toList() ??
              const <String>[],
    remoteMetadata: rawRemoteMetadata is Map
        ? Map<String, dynamic>.from(rawRemoteMetadata)
        : null,
    lyricsPath: extras?['lyricsPath'] as String?,
    isFavorite: extras?['isFavorite'] == true,
    lastPlayedPosition: Duration(
      milliseconds: (extras?['lastPlayedPositionMs'] as num?)?.toInt() ?? 0,
    ),
    fileSizeBytes: (extras?['fileSizeBytes'] as num?)?.toInt(),
    modifiedAt: extras?['modifiedAt'] is String
        ? DateTime.tryParse(extras!['modifiedAt'] as String)
        : null,
    scannedAt: extras?['scannedAt'] is String
        ? DateTime.tryParse(extras!['scannedAt'] as String)
        : null,
  );
}
