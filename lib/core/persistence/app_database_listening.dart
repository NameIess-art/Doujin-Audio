part of 'app_database.dart';

const _listeningHistoryEditedAtKey = 'listening_history_edited_at_v1';
const _listeningActivityPlaybackAtKey = 'listening_activity_playback_at_v1';

typedef ListeningHistoryRowRecord = ({
  String workKey,
  MusicTrack track,
  int lastPlayedAtMs,
  int legacyOrder,
});

extension AppDatabaseListening on AppDatabase {
  static MusicTrack decodeListeningHistoryTrack(Map<String, Object?> row) =>
      _listeningHistoryTrackFromRow(row);
  Future<bool> importListeningBatch(
    String batchId,
    List<ListeningDayRecord> days,
  ) => _runDatabaseWrite<bool>(
    (db) => db.transaction((txn) async {
      await txn.rawInsert(
        'INSERT OR IGNORE INTO listening_imports(batch_id) VALUES (?)',
        [batchId],
      );
      // SQLite's last_insert_rowid survives INSERT OR IGNORE; changes() does not.
      final changes = sqliteFirstIntValue(
        await txn.rawQuery('SELECT changes()'),
      );
      if (changes == 0) return false;
      if (days.isEmpty) return true;

      final dayTotals = <String, int>{};
      final workDaysByDate = <String, Map<String, int>>{};
      final pendingHistory =
          <String, ({ListeningWorkRecord work, int legacyOrder})>{};
      for (final day in days) {
        dayTotals[day.date] = (dayTotals[day.date] ?? 0) + day.totalMs;
        if (day.works.isEmpty) continue;
        final workTotals = workDaysByDate.putIfAbsent(
          day.date,
          () => <String, int>{},
        );
        for (final work in day.works) {
          workTotals[work.workKey] =
              (workTotals[work.workKey] ?? 0) + work.milliseconds;
          final previous = pendingHistory[work.workKey];
          if (previous == null ||
              work.lastPlayedAtMs >= previous.work.lastPlayedAtMs) {
            pendingHistory[work.workKey] = (work: work, legacyOrder: 0);
          }
        }
      }

      final existingDays = await _loadExistingListeningDays(
        txn,
        dayTotals.keys.toList(growable: false),
      );
      final existingWorkDays = await _loadExistingListeningWorkDays(
        txn,
        workDaysByDate,
      );

      final batch = txn.batch();
      for (final MapEntry(key: date, value: totalMs) in dayTotals.entries) {
        if (existingDays.contains(date)) {
          batch.rawUpdate(
            'UPDATE listening_days SET milliseconds = milliseconds + ? '
            'WHERE date = ?',
            [totalMs, date],
          );
        } else {
          batch.insert('listening_days', {
            'date': date,
            'milliseconds': totalMs,
          });
        }
      }
      for (final MapEntry(key: date, value: workTotals)
          in workDaysByDate.entries) {
        final existingWorks = existingWorkDays[date];
        for (final MapEntry(key: workKey, value: milliseconds)
            in workTotals.entries) {
          if (existingWorks != null && existingWorks.contains(workKey)) {
            batch.rawUpdate(
              'UPDATE listening_work_days SET milliseconds = milliseconds + ? '
              'WHERE date = ? AND work_key = ?',
              [milliseconds, date, workKey],
            );
          } else {
            batch.insert('listening_work_days', {
              'date': date,
              'work_key': workKey,
              'milliseconds': milliseconds,
            });
          }
        }
      }
      await _enqueueListeningHistoryUpserts(txn, batch, pendingHistory);
      await batch.commit(noResult: true);
      return true;
    }),
  );

  Future<List<Map<String, Object?>>> loadListeningDays() =>
      _runDatabaseReadSync(
        (db) => db.query('listening_days', orderBy: 'date'),
      );

  Future<List<({String workKey, MusicTrack track, int milliseconds})>>
  loadWorkDurationsForDate(DateTime date) {
    final day = date.toLocal().toIso8601String().split('T').first;
    return _runDatabaseReadSync((db) {
      final rows = db.select(
        '''
        SELECT h.*, w.milliseconds AS heard_ms
        FROM listening_work_days w
        JOIN listening_history h ON h.work_key = w.work_key
        WHERE w.date = ? AND w.milliseconds > 0
        ORDER BY w.milliseconds DESC, w.work_key
      ''',
        [day],
      );
      return [
        for (final row in rows)
          (
            workKey: row['work_key'] as String,
            track: _listeningHistoryTrackFromRow(row),
            milliseconds: row['heard_ms'] as int,
          ),
      ];
    });
  }

  Future<List<({String workKey, MusicTrack track, int milliseconds})>>
  loadWorkDurationsInRange({DateTime? start, DateTime? endExclusive}) {
    String dayText(DateTime value) =>
        value.toLocal().toIso8601String().split('T').first;
    final where = <String>['w.milliseconds > 0'];
    final args = <Object?>[];
    if (start != null) {
      where.add('w.date >= ?');
      args.add(dayText(start));
    }
    if (endExclusive != null) {
      where.add('w.date < ?');
      args.add(dayText(endExclusive));
    }
    return _runDatabaseReadSync((db) {
      final rows = db.select(
        '''
        SELECT w.work_key AS agg_work_key,
               SUM(w.milliseconds) AS heard_ms,
               h.work_key AS hist_work_key,
               h.track_path,
               h.display_name,
               h.group_key,
               h.group_title,
               h.group_subtitle,
               h.is_single,
               h.is_video,
               h.duration_ms,
               h.remote_cover_url,
               h.cover_cache_path,
               h.manual_cover_path,
               h.remote_metadata_kind,
               h.extras_json
        FROM listening_work_days w
        LEFT JOIN listening_history h ON h.work_key = w.work_key
        WHERE ${where.join(' AND ')}
        GROUP BY w.work_key
        HAVING heard_ms > 0
        ORDER BY heard_ms DESC, w.work_key
      ''',
        args,
      );
      return [
        for (final row in rows)
          (
            workKey: row['agg_work_key'] as String,
            track: row['hist_work_key'] != null
                ? _listeningHistoryTrackFromRow(row)
                : _fallbackListeningTrackForWorkKey(
                    row['agg_work_key'] as String,
                  ),
            milliseconds: (row['heard_ms'] as num).toInt(),
          ),
      ];
    });
  }

  MusicTrack _fallbackListeningTrackForWorkKey(String workKey) {
    final label = workKey.startsWith('rj:')
        ? workKey.substring(3)
        : workKey;
    return MusicTrack(
      path: '',
      displayName: label,
      groupKey: workKey,
      groupTitle: label,
      groupSubtitle: '',
      isSingle: false,
    );
  }

  Future<double?> loadOtherDeviceShare() => _runDatabaseReadSync((db) {
    // The local ledger is checkpointed only on sync. Use live daily totals
    // as the denominator so subsequent local playback is included.
    final row = db
        .select(
          '''
      SELECT SUM(milliseconds) AS peers,
             (SELECT SUM(milliseconds) FROM listening_days) AS total
      FROM sync_listening_day_ledger
      WHERE milliseconds > 0 AND device_id <> (
        SELECT TRIM(value) FROM app_kv_settings WHERE key = ? AND TRIM(value) <> ''
      )
    ''',
          [_crossPlatformSyncDeviceIdKey],
        )
        .single;
    final peers = row['peers'] as int?;
    final total = row['total'] as int?;
    if (peers == null ||
        total == null ||
        total <= 0 ||
        peers <= 0 ||
        peers > total) {
      return null;
    }
    return peers / total;
  });

  Future<Map<String, int>> loadListeningWorkTotalMilliseconds(
    Iterable<String> workKeys,
  ) {
    final keys = workKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return Future.value(const <String, int>{});
    return _runDatabaseReadSync((db) {
      final totals = <String, int>{};
      for (final chunk in _stringChunks(keys)) {
        final placeholders = _sqlPlaceholders(chunk.length);
        final rows = db.select(
          'SELECT work_key, SUM(milliseconds) AS total_ms '
          'FROM listening_work_days '
          'WHERE work_key IN ($placeholders) '
          'GROUP BY work_key',
          chunk,
        );
        for (final row in rows) {
          final key = row['work_key'] as String?;
          final total = (row['total_ms'] as num?)?.toInt() ?? 0;
          if (key != null && total > 0) {
            totals[key] = total;
          }
        }
      }
      return totals;
    });
  }

  Future<Set<String>> loadRecentlyPlayedWorkKeys(
    Iterable<String> workKeys,
    DateTime since,
  ) {
    final keys = workKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return Future.value(const <String>{});
    final day = since.toLocal().toIso8601String().split('T').first;
    final sinceMs = since.millisecondsSinceEpoch;
    return _runDatabaseReadSync((db) {
      final recent = <String>{};
      for (final chunk in _stringChunks(keys)) {
        final placeholders = _sqlPlaceholders(chunk.length);
        final history = db.select(
          '''
          SELECT work_key FROM listening_history
          WHERE work_key IN ($placeholders) AND last_played_at_ms >= ?
        ''',
          [...chunk, sinceMs],
        );
        final usage = db.select(
          '''
          SELECT DISTINCT work_key FROM listening_work_days
          WHERE work_key IN ($placeholders) AND date > ?
        ''',
          [...chunk, day],
        );
        for (final row in history) {
          recent.add(row['work_key']! as String);
        }
        for (final row in usage) {
          recent.add(row['work_key']! as String);
        }
      }
      return recent;
    });
  }

  Future<int> countListeningHistory() => _runDatabaseReadSync(
    (db) =>
        sqliteFirstIntValue(db.select('SELECT COUNT(*) FROM listening_history'))!,
  );

  Future<List<Map<String, Object?>>> loadListeningHistory({
    int limit = 40,
    int? start,
    int? end,
    (int, int, String)? after,
  }) => _runDatabaseReadSync((db) {
    final (:where, :args) = _buildListeningHistoryFilter(
      start: start,
      end: end,
      after: after,
    );
    return db.query(
      'listening_history',
      where: where,
      whereArgs: args,
      orderBy: 'last_played_at_ms DESC, legacy_order, work_key',
      limit: limit,
    );
  });

  /// Queries listening history and decodes `extras_json` into typed
  /// [MusicTrack] records directly inside the read-only WAL worker isolate.
  Future<List<ListeningHistoryRowRecord>> loadListeningHistoryRecords({
    int limit = 40,
    String keyword = '',
    int? start,
    int? end,
    (int, int, String)? after,
  }) => _runDatabaseReadSync((db) {
    final (:where, :args) = _buildListeningHistoryFilter(
      start: start,
      end: end,
      after: after,
    );
    final sql = StringBuffer('SELECT * FROM listening_history');
    final parameters = <Object>[...?args];
    if (where != null) sql.write(' WHERE $where');
    if (keyword.isNotEmpty) {
      sql.write(where == null ? ' WHERE ' : ' AND ');
      // Include locally edited work titles, which may differ from the snapshot.
      sql.write(r'''
        (instr(lower(group_title), ?) OR instr(lower(group_subtitle), ?)
          OR instr(lower(display_name), ?) OR instr(lower(work_key), ?)
          OR CASE WHEN json_valid(extras_json) THEN
            instr(lower(json_extract(extras_json, '$.remoteMetadata.title')), ?)
            OR instr(lower(json_extract(extras_json, '$.remoteMetadata.rjCode')), ?)
            OR instr(lower(json_extract(extras_json, '$.remoteMetadata.sourceId')), ?)
            OR instr(lower(json_extract(extras_json, '$.remoteMetadata.syncWorkKey')), ?)
            OR EXISTS (
              SELECT 1 FROM json_each(extras_json, '$.remoteMetadata.resources') r
              WHERE r.type = 'object' AND instr(lower(json_extract(r.value, '$.code')), ?)
            )
          END OR EXISTS (
            SELECT 1 FROM audio_details d
            WHERE d.target_type = CASE WHEN is_single = 1
              THEN 'singleAudioFile' ELSE 'libraryRootFolder' END
              AND d.target_path = CASE WHEN is_single = 1 THEN track_path ELSE group_key END
              AND (instr(lower(d.work_title), ?) OR instr(lower(d.rj_code), ?))
          ))
      ''');
      parameters.addAll(List.filled(11, keyword));
    }
    sql.write(
      ' ORDER BY last_played_at_ms DESC, legacy_order, work_key LIMIT ?',
    );
    final rows = db.select(sql.toString(), [...parameters, limit]);
    return [for (final row in rows) _listeningHistoryRecordFromRow(row)];
  });

  Future<void> removeListeningHistoryEntries(Set<String>? keys) =>
      _runDatabaseWrite(
        (db) => db.transaction((txn) async {
          if (keys != null && keys.isEmpty) return;
          final now = DateTime.now().millisecondsSinceEpoch;
          // Capture tombstones and the playback watermark before deleting rows.
          // Chunk selections to stay below the Android SQLite parameter limit.
          final chunks = keys == null
              ? [<String>[]]
              : _stringChunks(keys.toList());
          for (final chunk in chunks) {
            final where = keys == null
                ? ''
                : 'WHERE work_key IN (${_sqlPlaceholders(chunk.length)})';
            await txn.rawInsert(
              '''
            INSERT OR REPLACE INTO sync_listening_history_edits(work_key, updated_at_ms, deleted)
            SELECT work_key, MAX(?, last_played_at_ms + 1, COALESCE((
              SELECT updated_at_ms + 1 FROM sync_listening_history_edits e
              WHERE e.work_key = listening_history.work_key
            ), 0)), 1 FROM listening_history $where
          ''',
              [now, ...chunk],
            );
            await txn.rawInsert(
              '''
            INSERT OR REPLACE INTO app_kv_settings(key, value)
            SELECT ?, MAX(latest, COALESCE((
              SELECT CAST(value AS INTEGER) FROM app_kv_settings WHERE key = ?
            ), -1)) FROM (SELECT MAX(last_played_at_ms) AS latest FROM listening_history $where) WHERE latest IS NOT NULL
          ''',
              [
                _listeningActivityPlaybackAtKey,
                _listeningActivityPlaybackAtKey,
                ...chunk,
              ],
            );
            await txn.rawDelete('DELETE FROM listening_history $where', chunk);
          }
          await txn.rawInsert(
            '''
          INSERT OR REPLACE INTO app_kv_settings(key, value)
          SELECT ?, latest FROM (SELECT MAX(updated_at_ms) AS latest FROM sync_listening_history_edits) WHERE latest IS NOT NULL
        ''',
            [_listeningHistoryEditedAtKey],
          );
        }),
      );

  Future<Map<String, Object?>?> removeListeningHistoryEntry(String workKey) =>
      _runDatabaseWrite<Map<String, Object?>?>(
        (db) => db.transaction((txn) async {
          final entry = await _findListeningHistoryEntry(txn, workKey);
          if (entry == null) return null;
          await txn.delete(
            'listening_history',
            where: 'work_key = ?',
            whereArgs: [workKey],
          );
          // A history deletion does not undo the underlying listening time.
          await txn.rawInsert(
            'INSERT OR REPLACE INTO app_kv_settings (key, value) '
            'VALUES (?, MAX(?, COALESCE((SELECT CAST(value AS INTEGER) '
            'FROM app_kv_settings WHERE key = ?), -1)))',
            [
              _listeningActivityPlaybackAtKey,
              entry['last_played_at_ms'],
              _listeningActivityPlaybackAtKey,
            ],
          );
          await _recordListeningHistoryEdit(
            txn,
            workKey,
            deleted: true,
            lastPlayedAtMs: entry['last_played_at_ms'] as int? ?? 0,
          );
          return entry;
        }),
      );

  Future<void> restoreListeningHistoryEntry(
    ListeningWorkRecord work, {
    required int legacyOrder,
  }) => _runDatabaseWrite(
    // Playback can recreate the entry while its Undo prompt is still open.
    (db) => db.transaction((txn) async {
      await txn.insert(
        'listening_history',
        _listeningHistoryRowFromTrack(
          work.workKey,
          work.track,
          lastPlayedAtMs: work.lastPlayedAtMs,
          legacyOrder: legacyOrder,
        ),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      if (sqliteFirstIntValue(await txn.rawQuery('SELECT changes()')) != 0) {
        await _recordListeningHistoryEdit(
          txn,
          work.workKey,
          deleted: false,
          lastPlayedAtMs: work.lastPlayedAtMs,
        );
      }
    }),
  );

  Future<Map<String, Object?>?> findListeningTrack(String key) =>
      _runDatabaseReadSync((db) {
        final rows = db.query(
          'listening_history',
          where: 'work_key = ?',
          whereArgs: [key],
        );
        return rows.firstOrNull;
      });

  Future<MusicTrack?> findListeningHistoryTrack(String key) =>
      _runDatabaseReadSync((db) {
        final rows = db.select(
          'SELECT * FROM listening_history WHERE work_key = ?',
          [key],
        );
        return rows.isEmpty ? null : _listeningHistoryTrackFromRow(rows.first);
      });

  Future<void> seedListeningHistory(List<ListeningWorkRecord> works) =>
      _runDatabaseWrite(
        (db) => db.transaction((txn) async {
          await txn.rawInsert(
            'INSERT OR IGNORE INTO listening_imports(batch_id) VALUES (?)',
            ['legacy-history'],
          );
          final seed = sqliteFirstIntValue(
            await txn.rawQuery('SELECT changes()'),
          );
          if (seed == 1 && works.isNotEmpty) {
            final pending =
                <String, ({ListeningWorkRecord work, int legacyOrder})>{};
            for (var index = 0; index < works.length; index++) {
              final work = works[index];
              final previous = pending[work.workKey];
              if (previous == null) {
                pending[work.workKey] = (work: work, legacyOrder: index);
              } else if (work.lastPlayedAtMs >= previous.work.lastPlayedAtMs) {
                pending[work.workKey] = (
                  work: work,
                  legacyOrder: previous.legacyOrder,
                );
              }
            }
            final batch = txn.batch();
            await _enqueueListeningHistoryUpserts(txn, batch, pending);
            await batch.commit(noResult: true);
          }
          await _backfillHistoryRjCodes(txn);
        }),
      );
}

String? _historyMetadataRjCode(Map<Object?, Object?>? metadata) =>
    CrossPlatformMediaIdentity.normalizeRjCode(metadata?['rjCode']?.toString());

Future<void> _backfillHistoryRjCodes(Transaction txn) async {
  await txn.rawInsert(
    'INSERT OR IGNORE INTO listening_imports(batch_id) VALUES (?)',
    ['history-rj-v1'],
  );
  if (sqliteFirstIntValue(await txn.rawQuery('SELECT changes()')) == 0) return;

  final rows = await txn.rawQuery('''
    SELECT h.work_key, h.extras_json, d.rj_code
    FROM listening_history h
    JOIN audio_details d
      ON d.target_type = CASE WHEN h.is_single = 1
        THEN 'singleAudioFile' ELSE 'libraryRootFolder' END
      AND d.target_path = CASE WHEN h.is_single = 1
        THEN h.track_path ELSE h.group_key END
    WHERE h.remote_metadata_kind IS NULL AND d.rj_code != ''
  ''');
  final batch = txn.batch();
  for (final row in rows) {
    final code = CrossPlatformMediaIdentity.normalizeRjCode(
      row['rj_code'] as String?,
    );
    if (code == null) continue;
    final extras = _decodeJsonMap(row['extras_json']) ?? <String, Object?>{};
    final metadata = (extras['remoteMetadata'] as Map?)?.cast<String, Object?>();
    if (_historyMetadataRjCode(metadata) != null) continue;
    extras['remoteMetadata'] = {...?metadata, 'rjCode': code};
    batch.update(
      'listening_history',
      {'extras_json': jsonEncode(extras)},
      where: 'work_key = ?',
      whereArgs: [row['work_key']],
    );
  }
  await batch.commit(noResult: true);
}

Future<Map<String, Object?>?> _findListeningHistoryEntry(
  DatabaseExecutor db,
  String workKey,
) async {
  final rows = await db.query(
    'listening_history',
    where: 'work_key = ?',
    whereArgs: [workKey],
  );
  return rows.firstOrNull;
}

Future<void> _recordListeningHistoryEdit(
  Transaction txn,
  String workKey, {
  required bool deleted,
  required int lastPlayedAtMs,
}) async {
  final existing = (await _loadListeningHistoryEdits(txn, [workKey]))[workKey];
  final timestamp = max(
    DateTime.now().millisecondsSinceEpoch,
    max(lastPlayedAtMs, existing?.updatedAtMs ?? 0) + 1,
  );
  await txn.insert('sync_listening_history_edits', {
    'work_key': workKey,
    'updated_at_ms': timestamp,
    'deleted': deleted ? 1 : 0,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  await txn.insert('app_kv_settings', {
    'key': _listeningHistoryEditedAtKey,
    'value': timestamp.toString(),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
}

typedef _HistoryEdit = ({int updatedAtMs, bool deleted});

Future<Map<String, _HistoryEdit>> _loadListeningHistoryEdits(
  DatabaseExecutor db,
  Iterable<String> keys,
) async => {
  for (final row in await _queryWhereIn(
    db,
    'sync_listening_history_edits',
    'work_key',
    keys,
  ))
    row['work_key']! as String: (
      updatedAtMs: row['updated_at_ms']! as int,
      deleted: row['deleted'] == 1,
    ),
};

Future<Set<String>> _loadExistingListeningDays(
  DatabaseExecutor db,
  List<String> dates,
) async => {
  for (final row in await _queryWhereIn(
    db,
    'listening_days',
    'date',
    dates,
    columns: const ['date'],
  ))
    row['date']! as String,
};

Future<Map<String, Set<String>>> _loadExistingListeningWorkDays(
  DatabaseExecutor db,
  Map<String, Map<String, int>> workDaysByDate,
) async {
  final existing = <String, Set<String>>{};
  for (final MapEntry(key: date, value: workTotals) in workDaysByDate.entries) {
    final rows = await _queryWhereIn(
      db,
      'listening_work_days',
      'work_key',
      workTotals.keys,
      columns: const ['work_key'],
      extraWhere: 'date = ?',
      prefixArgs: [date],
    );
    if (rows.isEmpty) continue;
    existing[date] = {for (final row in rows) row['work_key']! as String};
  }
  return existing;
}

Future<void> _enqueueListeningHistoryUpserts(
  DatabaseExecutor db,
  Batch batch,
  Map<String, ({ListeningWorkRecord work, int legacyOrder})> pending,
) async {
  if (pending.isEmpty) return;
  // Query-then-insert/update inside the enclosing transaction avoids SQLite
  // UPSERT syntax (3.24+), which older Android libsqlite builds lack.
  final existingHistory = <String, Map<String, Object?>>{
    for (final row in await _queryWhereIn(
      db,
      'listening_history',
      'work_key',
      pending.keys,
      columns: const ['work_key', 'last_played_at_ms', 'extras_json'],
    ))
      row['work_key']! as String: row,
  };
  final edits = await _loadListeningHistoryEdits(
    db,
    pending.keys.where((key) => !existingHistory.containsKey(key)),
  );
  for (final MapEntry(key: workKey, value: entry) in pending.entries) {
    final current = existingHistory[workKey];
    if (current == null) {
      final edit = edits[workKey];
      if (edit != null &&
          edit.deleted &&
          entry.work.lastPlayedAtMs <= edit.updatedAtMs) {
        continue;
      }
      batch.insert(
        'listening_history',
        _listeningHistoryRowFromTrack(
          entry.work.workKey,
          entry.work.track,
          lastPlayedAtMs: entry.work.lastPlayedAtMs,
          legacyOrder: entry.legacyOrder,
        ),
      );
    } else if (entry.work.lastPlayedAtMs >=
        (current['last_played_at_ms'] as int)) {
      var track = entry.work.track;
      if (_historyMetadataRjCode(track.remoteMetadata) == null) {
        final extras = _decodeJsonMap(current['extras_json']);
        final previous = _historyMetadataRjCode(extras?['remoteMetadata'] as Map<Object?, Object?>?);
        if (previous != null) {
          track = track.copyWith(
            remoteMetadata: {...?track.remoteMetadata, 'rjCode': previous},
          );
        }
      }
      batch.update(
        'listening_history',
        _listeningHistoryTrackUpdateColumns(
          track,
          lastPlayedAtMs: entry.work.lastPlayedAtMs,
        ),
        where: 'work_key = ?',
        whereArgs: [workKey],
      );
    }
  }
}

Map<String, Object?> _listeningHistoryRowFromTrack(
  String workKey,
  MusicTrack track, {
  required int lastPlayedAtMs,
  required int legacyOrder,
}) => <String, Object?>{
  'work_key': workKey,
  ..._listeningHistoryTrackUpdateColumns(track, lastPlayedAtMs: lastPlayedAtMs),
  'legacy_order': legacyOrder,
};

Map<String, Object?> _listeningHistoryTrackUpdateColumns(
  MusicTrack track, {
  required int lastPlayedAtMs,
}) {
  final extras = <String, Object?>{
    if (track.tags.isNotEmpty) 'tags': track.tags,
    if (track.remoteMetadata != null && track.remoteMetadata!.isNotEmpty)
      'remoteMetadata': track.remoteMetadata,
    if (track.lyricsPath != null && track.lyricsPath!.isNotEmpty)
      'lyricsPath': track.lyricsPath,
    if (track.isFavorite) 'isFavorite': true,
    if (track.lastPlayedPosition.inMilliseconds > 0)
      'lastPlayedPositionMs': track.lastPlayedPosition.inMilliseconds,
    if (track.fileSizeBytes != null) 'fileSizeBytes': track.fileSizeBytes,
    if (track.modifiedAt != null)
      'modifiedAt': track.modifiedAt!.toIso8601String(),
    if (track.scannedAt != null)
      'scannedAt': track.scannedAt!.toIso8601String(),
  };
  return <String, Object?>{
    ..._trackIdentityColumns(track, pathColumn: 'track_path'),
    'remote_cover_url': track.remoteCoverUrl,
    'cover_cache_path': track.coverCachePath,
    'manual_cover_path': track.manualCoverPath,
    'remote_metadata_kind': track.remoteMetadataKind,
    'extras_json': extras.isEmpty ? null : jsonEncode(extras),
    'last_played_at_ms': lastPlayedAtMs,
  };
}

({String? where, List<Object>? args}) _buildListeningHistoryFilter({
  int? start,
  int? end,
  (int, int, String)? after,
}) {
  final conditions = <String>[];
  final args = <Object>[];
  if (start != null && end != null) {
    conditions.add(
      'last_played_at_ms > 0 AND last_played_at_ms >= ? AND last_played_at_ms < ?',
    );
    args.addAll([start, end]);
  }
  if (after != null) {
    conditions.add(
      '(last_played_at_ms < ? OR (last_played_at_ms = ? AND (legacy_order, work_key) > (?, ?)))',
    );
    args.addAll([after.$1, after.$1, after.$2, after.$3]);
  }
  return (
    where: conditions.isEmpty ? null : conditions.join(' AND '),
    args: args.isEmpty ? null : args,
  );
}

ListeningHistoryRowRecord _listeningHistoryRecordFromRow(
  Map<String, Object?> row,
) => (
  workKey: row['work_key'] as String,
  track: _listeningHistoryTrackFromRow(row),
  lastPlayedAtMs: row['last_played_at_ms'] as int,
  legacyOrder: row['legacy_order'] as int,
);

MusicTrack _listeningHistoryTrackFromRow(Map<String, Object?> row) {
  final extras = _decodeJsonMap(row['extras_json']);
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
