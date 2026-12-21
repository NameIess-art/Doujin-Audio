part of 'app_database.dart';

extension AppDatabaseWorkIndex on AppDatabase {
  Future<void> replaceLibraryWorkIndex(
    Iterable<LibraryWorkIndexRecord> works, {
    Iterable<(String, String)> removedTargets = const [],
    void Function()? checkCurrent,
  }) async {
    final records = works.toList(growable: false);
    final removed = removedTargets.toList(growable: false);
    if (records.isEmpty && removed.isEmpty) return;
    for (final work in records) {
      if (work.targetPath.trim().isEmpty || work.sourceRoot.trim().isEmpty) {
        throw ArgumentError('Prepared work paths must not be empty.');
      }
    }
    if (checkCurrent == null) {
      await _runDatabaseWriteSync((db) {
        _replaceLibraryWorkIndexSync(db, records, removed);
      }, transactional: true);
      return;
    }
    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        checkCurrent();
        var batch = txn.batch();
        Future<void> flush() async {
          if (batch.length == 0) return;
          await batch.commit(noResult: true);
          checkCurrent();
          batch = txn.batch();
        }

        void remove(String type, String key) {
          final args = [type, key];
          for (final table in ['library_work_entries', 'library_work_index']) {
            batch.delete(
              table,
              where: 'target_type = ? AND target_match_key = ?',
              whereArgs: args,
            );
          }
        }

        final removedKeys = <(String, String)>[];
        final insertedKeys = <(String, String)>[];
        for (final (type, path) in removed) {
          final key = PathMatcher.equivalenceKey(path);
          remove(type, key);
          removedKeys.add((type, key));
          if (batch.length >= 400) await flush();
        }
        for (final work in records) {
          final key = PathMatcher.equivalenceKey(work.targetPath);
          remove(work.targetType, key);
          insertedKeys.add((work.targetType, key));
          batch.insert('library_work_index', _workIndexInsertRow(work, key));
          for (final entry in work.entries) {
            batch.insert(
              'library_work_entries',
              _workEntryInsertRow(work.targetType, key, entry),
            );
            // Keep channel encoding bounded while the enclosing transaction
            // still publishes all of the prepared works together.
            if (batch.length >= 400) await flush();
          }
          if (batch.length >= 400) await flush();
        }
        await flush();
        if (insertedKeys.isNotEmpty) {
          await _refreshMaterializedWorkDates(txn, insertedKeys);
        }
        await _refreshLibrarySearchFtsForKeys(
          txn,
          insertedKeys.followedBy(removedKeys),
        );
        checkCurrent();
      }),
    );
  }

  Future<bool> updateLibraryWorkCover(
    String type,
    String path, {
    required String coverPath,
    required String? thumbnailPath,
  }) async {
    return _runDatabaseWriteSync((db) {
      final count = db.update(
        'library_work_index',
        {'cover_path': coverPath, 'thumbnail_path': thumbnailPath},
        where: 'target_type = ? AND target_match_key = ?',
        whereArgs: [type, PathMatcher.equivalenceKey(path)],
      );
      return count != 0;
    });
  }

  Future<LibraryWorkIndexRecord?> loadLibraryWorkIndex(
    String type,
    String path, {
    bool includeEntries = true,
  }) => _runDatabaseReadSync((db) {
    final key = PathMatcher.equivalenceKey(path);
    final rows = db.select(
      'SELECT * FROM library_work_index '
      'WHERE target_type = ? AND target_match_key = ?',
      [type, key],
    );
    if (rows.isEmpty) return null;
    final entries = includeEntries
        ? db
              .select(
                'SELECT * FROM library_work_entries '
                'WHERE target_type = ? AND target_match_key = ? '
                'ORDER BY sort_order, relative_path',
                [type, key],
              )
              .map(_workEntryFromRow)
              .toList(growable: false)
        : const <LibraryWorkEntryRecord>[];
    return _hydrateWorkIndexRowsSync(
      db,
      [rows.single],
      entries: entries,
    ).single;
  });

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkCards({
    int offset = 0,
    int? limit,
  }) {
    if (offset < 0 || (limit != null && limit < 0)) {
      throw ArgumentError('Work pagination must not be negative.');
    }
    if (limit == 0) return Future.value(const []);
    return _runDatabaseReadSync((db) {
      final effectiveLimit = limit ?? (offset > 0 ? -1 : null);
      final sql = StringBuffer(
        'SELECT * FROM library_work_index ORDER BY target_type, target_match_key',
      );
      final args = <Object?>[];
      if (effectiveLimit != null) {
        sql.write(' LIMIT ?');
        args.add(effectiveLimit);
      }
      if (offset > 0) {
        sql.write(' OFFSET ?');
        args.add(offset);
      }
      final rows = db.select(sql.toString(), args);
      return _hydrateWorkIndexRowsSync(db, rows);
    });
  }

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkCardsForTargets(
    Iterable<(String, String)> targets,
  ) {
    final targetList = targets.toList(growable: false);
    if (targetList.isEmpty) return Future.value(const []);
    return _runDatabaseReadSync((db) {
      final ordered = [
        for (final (type, path) in targetList)
          (type, PathMatcher.equivalenceKey(path)),
      ];
      final rows = <String, Map<String, Object?>>{};
      final byType = <String, Set<String>>{};
      for (final (type, key) in ordered) {
        byType.putIfAbsent(type, () => <String>{}).add(key);
      }
      for (final entry in byType.entries) {
        for (final chunk in _stringChunks(entry.value)) {
          final placeholders = _sqlPlaceholders(chunk.length);
          final values = db.select(
            'SELECT * FROM library_work_index '
            'WHERE target_type = ? AND target_match_key IN ($placeholders)',
            [entry.key, ...chunk],
          );
          for (final row in values) {
            rows['${row['target_type']}\x1f${row['target_match_key']}'] = row;
          }
        }
      }
      return _hydrateWorkIndexRowsSync(db, [
        for (final (type, key) in ordered) ?rows['$type\x1f$key'],
      ]);
    });
  }

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkIndexesForTargets(
    Iterable<(String, String)> targets,
  ) {
    final targetList = targets.toList(growable: false);
    if (targetList.isEmpty) return Future.value(const []);
    return _runDatabaseReadSync((db) {
      final ordered = [
        for (final (type, path) in targetList)
          (type, PathMatcher.equivalenceKey(path)),
      ];
      final rowsByKey = <String, Map<String, Object?>>{};
      final entriesByKey = <String, List<LibraryWorkEntryRecord>>{};
      final byType = <String, Set<String>>{};
      for (final (type, matchKey) in ordered) {
        byType.putIfAbsent(type, () => <String>{}).add(matchKey);
      }
      for (final entry in byType.entries) {
        for (final chunk in _stringChunks(entry.value)) {
          final placeholders = _sqlPlaceholders(chunk.length);
          final args = <Object?>[entry.key, ...chunk];
          final workRows = db.select(
            'SELECT * FROM library_work_index '
            'WHERE target_type = ? AND target_match_key IN ($placeholders)',
            args,
          );
          for (final row in workRows) {
            rowsByKey['${row['target_type']}\x1f${row['target_match_key']}'] =
                row;
          }
          if (workRows.isEmpty) continue;
          final entryRows = db.select(
            'SELECT * FROM library_work_entries '
            'WHERE target_type = ? AND target_match_key IN ($placeholders) '
            'ORDER BY target_type, target_match_key, sort_order, relative_path',
            args,
          );
          for (final row in entryRows) {
            final key = '${row['target_type']}\x1f${row['target_match_key']}';
            entriesByKey.putIfAbsent(key, () => []).add(_workEntryFromRow(row));
          }
        }
      }
      return [
        for (final (type, matchKey) in ordered)
          if (rowsByKey['$type\x1f$matchKey'] case final row?)
            _workIndexFromRow(
              row,
              entries: entriesByKey['$type\x1f$matchKey'] ?? const [],
            ),
      ];
    });
  }

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkIndexes({
    bool forSearch = false,
  }) {
    return _runDatabaseReadSync((db) {
      final rows = db.select(
        'SELECT * FROM library_work_index ORDER BY target_type, target_match_key',
      );
      final entries = db.select(
        forSearch
            ? 'SELECT * FROM library_work_entries '
                  "WHERE kind IN ('folder','audio','video') "
                  'ORDER BY target_type, target_match_key, sort_order, relative_path'
            : 'SELECT * FROM library_work_entries '
                  'ORDER BY target_type, target_match_key, sort_order, relative_path',
      );
      final byTarget = _groupWorkEntryRows(entries);
      if (forSearch) {
        return [
          for (final row in rows)
            _workIndexFromRow(
              row,
              entries:
                  byTarget['${row['target_type']}\x1f${row['target_match_key']}'] ??
                  const [],
            ),
        ];
      }
      return _hydrateWorkIndexRowsSync(db, rows, entriesByTarget: byTarget);
    });
  }

  Future<int> countLibraryWorkCards() => _runDatabaseReadSync(
    (db) =>
        sqliteFirstIntValue(db.select('SELECT COUNT(*) FROM library_work_index'))!,
  );

  Future<List<LibraryWorkEntryRecord>> loadLibraryWorkDirectory(
    String type,
    String path, {
    String parentPath = '',
  }) => _runDatabaseReadSync(
    (db) => db
        .select(
          'SELECT * FROM library_work_entries '
          'WHERE target_type = ? AND target_match_key = ? AND parent_path = ? '
          'ORDER BY sort_order, relative_path',
          [type, PathMatcher.equivalenceKey(path), parentPath],
        )
        .map(_workEntryFromRow)
        .toList(growable: false),
  );

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkPreparationStates() =>
      _runDatabaseReadSync(
        (db) => db
            .select(
              'SELECT * FROM library_work_index ORDER BY target_type, target_match_key',
            )
            .map(_workIndexFromRow)
            .toList(growable: false),
      );

  Future<void> clearLibraryWorkIndex() => _runDatabaseWriteSync((db) {
    db.delete('library_search_fts');
    db.delete('library_search_fts_keys');
    db.delete('library_work_entries');
    db.delete('library_work_index');
  }, transactional: true);

  /// Queries the FTS5 trigram index for works matching all [requiredTerms] and
  /// at least one of [optionalTerms] (when non-empty).
  ///
  /// Returns `null` when any term is shorter than 3 code points (the trigram
  /// minimum) or no text terms are provided, signaling callers to fall back to
  /// in-memory filtering.
  Future<Set<(String, String)>?> searchLibraryWorkTargets({
    required List<String> requiredTerms,
    required List<String> optionalTerms,
  }) async {
    final normalizedAll = [
      for (final term in requiredTerms)
        if (term.trim().isNotEmpty) term.trim(),
    ];
    final normalizedAny = [
      for (final term in optionalTerms)
        if (term.trim().isNotEmpty) term.trim(),
    ];
    if (normalizedAll.isEmpty && normalizedAny.isEmpty) return null;
    for (final term in [...normalizedAll, ...normalizedAny]) {
      if (term.runes.length < 3) return null;
    }
    String quote(String term) => '"${term.replaceAll('"', '""')}"';
    final parts = <String>[
      for (final term in normalizedAll) quote(term),
      if (normalizedAny.length == 1)
        quote(normalizedAny.single)
      else if (normalizedAny.length > 1)
        '(${normalizedAny.map(quote).join(' OR ')})',
    ];
    final matchExpression = parts.join(' AND ');
    return _runDatabaseReadSync((db) {
      final rows = db.rawQuery(
        'SELECT target_type, target_path FROM library_search_fts '
        'WHERE library_search_fts MATCH ?',
        [matchExpression],
      );
      return {
        for (final row in rows)
          (row['target_type']! as String, row['target_path']! as String),
      };
    });
  }

  Future<Map<(String, String), List<String>>> loadLibraryWorkArtifactPaths() =>
      _runDatabaseReadSync((db) {
        final rows = db.select('''
          SELECT target_type, target_path, cover_path AS artifact
            FROM library_work_index WHERE cover_path IS NOT NULL
          UNION ALL
          SELECT target_type, target_path, thumbnail_path AS artifact
            FROM library_work_index WHERE thumbnail_path IS NOT NULL
          UNION ALL
          SELECT w.target_type, w.target_path, e.thumbnail_path AS artifact
            FROM library_work_entries e JOIN library_work_index w
            ON w.target_type=e.target_type AND w.target_match_key=e.target_match_key
            WHERE e.thumbnail_path IS NOT NULL
        ''');
        final grouped = <(String, String), Set<String>>{};
        for (final row in rows) {
          final path = row['artifact']! as String;
          if (path.isEmpty) continue;
          grouped
              .putIfAbsent((
                row['target_type']! as String,
                row['target_path']! as String,
              ), () => {})
              .add(path);
        }
        return grouped.map(
          (target, paths) => MapEntry(target, paths.toList(growable: false)),
        );
      });
}

LibraryWorkIndexRecord _workIndexFromRow(
  Map<String, Object?> row, {
  List<LibraryWorkEntryRecord> entries = const [],
  AudioDetailRecord? detail,
  MusicTrack? firstTrack,
  int? addedAtMs,
  int? lastPlayedAtMs,
}) => LibraryWorkIndexRecord(
  targetType: row['target_type']! as String,
  targetPath: row['target_path']! as String,
  sourceRoot: row['source_root']! as String,
  title: row['title']! as String,
  trackCount: row['track_count']! as int,
  durationMs: row['duration_ms']! as int,
  hasSubtitle: row['has_subtitle'] == 1,
  coverPath: row['cover_path'] as String?,
  thumbnailPath: row['thumbnail_path'] as String?,
  sourceFingerprint: row['source_fingerprint']! as String,
  preparationVersion: row['preparation_version']! as int,
  generation: row['generation']! as int,
  entries: entries,
  detail: detail,
  firstTrack: firstTrack,
  addedAtMs: addedAtMs,
  lastPlayedAtMs: lastPlayedAtMs,
);

LibraryWorkEntryRecord _workEntryFromRow(Map<String, Object?> row) =>
    LibraryWorkEntryRecord(
      sourcePath: row['source_path']! as String,
      relativePath: row['relative_path']! as String,
      parentPath: row['parent_path']! as String,
      name: row['name']! as String,
      kind: row['kind']! as String,
      sizeBytes: row['size_bytes'] as int?,
      modifiedAtMs: row['modified_at_ms'] as int?,
      sortOrder: row['sort_order']! as int,
      thumbnailPath: row['thumbnail_path'] as String?,
      displayPath: row['display_path'] as String?,
      durationMs: row['duration_ms']! as int,
    );

Map<String, List<LibraryWorkEntryRecord>> _groupWorkEntryRows(
  List<Map<String, Object?>> entries,
) {
  final byTarget = <String, List<LibraryWorkEntryRecord>>{};
  for (final row in entries) {
    final key = '${row['target_type']}\x1f${row['target_match_key']}';
    byTarget.putIfAbsent(key, () => []).add(_workEntryFromRow(row));
  }
  return byTarget;
}

Map<String, Object?> _workIndexInsertRow(
  LibraryWorkIndexRecord work,
  String key,
) => <String, Object?>{
  'target_type': work.targetType,
  'target_path': PathMatcher.normalize(work.targetPath),
  'target_match_key': key,
  'source_root': PathMatcher.normalize(work.sourceRoot),
  'title': work.title,
  'track_count': work.trackCount,
  'duration_ms': work.durationMs,
  'has_subtitle': work.hasSubtitle ? 1 : 0,
  'cover_path': work.coverPath,
  'thumbnail_path': work.thumbnailPath,
  'source_fingerprint': work.sourceFingerprint,
  'preparation_version': work.preparationVersion,
  'generation': work.generation,
  'first_track_path': _firstMediaEntryPath(work),
  'added_at_ms': work.addedAtMs,
  'last_played_at_ms': work.lastPlayedAtMs,
};

Map<String, Object?> _workEntryInsertRow(
  String targetType,
  String key,
  LibraryWorkEntryRecord entry,
) => <String, Object?>{
  'target_type': targetType,
  'target_match_key': key,
  'source_path': PathMatcher.normalize(entry.sourcePath),
  'relative_path': entry.relativePath,
  'parent_path': entry.parentPath,
  'name': entry.name,
  'kind': entry.kind,
  'size_bytes': entry.sizeBytes,
  'modified_at_ms': entry.modifiedAtMs,
  'sort_order': entry.sortOrder,
  'thumbnail_path': entry.thumbnailPath,
  'display_path': entry.displayPath,
  'duration_ms': entry.durationMs,
};

void _replaceLibraryWorkIndexSync(
  SyncSqliteDatabase db,
  List<LibraryWorkIndexRecord> records,
  List<(String, String)> removed,
) {
  void remove(String type, String key) {
    final args = <Object?>[type, key];
    db.delete(
      'library_work_entries',
      where: 'target_type = ? AND target_match_key = ?',
      whereArgs: args,
    );
    db.delete(
      'library_work_index',
      where: 'target_type = ? AND target_match_key = ?',
      whereArgs: args,
    );
  }

  final removedKeys = <(String, String)>[];
  final insertedKeys = <(String, String)>[];
  for (final (type, path) in removed) {
    final key = PathMatcher.equivalenceKey(path);
    remove(type, key);
    removedKeys.add((type, key));
  }
  for (final work in records) {
    final key = PathMatcher.equivalenceKey(work.targetPath);
    remove(work.targetType, key);
    insertedKeys.add((work.targetType, key));
    db.insert('library_work_index', _workIndexInsertRow(work, key));
    for (final entry in work.entries) {
      db.insert(
        'library_work_entries',
        _workEntryInsertRow(work.targetType, key, entry),
      );
    }
  }
  if (insertedKeys.isNotEmpty) {
    _refreshMaterializedWorkDatesSync(db, insertedKeys);
  }
  _refreshLibrarySearchFtsForKeysSync(db, insertedKeys.followedBy(removedKeys));
}

List<LibraryWorkIndexRecord> _hydrateWorkIndexRowsSync(
  SyncSqliteDatabase db,
  List<Map<String, Object?>> rows, {
  List<LibraryWorkEntryRecord> entries = const [],
  Map<String, List<LibraryWorkEntryRecord>> entriesByTarget = const {},
}) {
  if (rows.isEmpty) return const [];
  final details = _loadAudioDetailRecordsSync(db, [
    for (final row in rows)
      (row['target_type']! as String, row['target_path']! as String),
  ]);
  final byTarget = {
    for (final detail in details)
      '${detail.targetType}\x1f${PathMatcher.equivalenceKey(detail.targetPath)}':
          detail,
  };
  final firstPathByTarget = <String, String>{};
  final addedAtByTarget = <String, int?>{};
  final lastPlayedByTarget = <String, int?>{};
  final fallbackMatchKeysByType = <String, List<String>>{};
  for (final row in rows) {
    final type = row['target_type']! as String;
    final matchKey = row['target_match_key']! as String;
    final key = '$type\x1f$matchKey';
    final firstTrackPath = row['first_track_path'] as String?;
    final trackCount = (row['track_count'] as num?)?.toInt() ?? 0;
    if (firstTrackPath != null && firstTrackPath.isNotEmpty) {
      firstPathByTarget[key] = firstTrackPath;
      addedAtByTarget[key] = (row['added_at_ms'] as num?)?.toInt();
      lastPlayedByTarget[key] = (row['last_played_at_ms'] as num?)?.toInt();
    } else if (trackCount > 0) {
      fallbackMatchKeysByType.putIfAbsent(type, () => []).add(matchKey);
    }
  }
  for (final entry in fallbackMatchKeysByType.entries) {
    for (final chunk in _stringChunks(entry.value.toSet())) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      final aggRows = db.select('''
        SELECT e.target_match_key,
          (SELECT first.source_path FROM library_work_entries first
           WHERE first.target_type = e.target_type
             AND first.target_match_key = e.target_match_key
             AND first.kind IN ('audio','video')
           ORDER BY first.sort_order, first.relative_path LIMIT 1) AS first_path,
          MIN(t.scanned_at_ms) AS added_at_ms,
          MAX(p.last_played_at_ms) AS last_played_at_ms
        FROM library_work_entries e
        LEFT JOIN tracks t ON t.path = e.source_path
        LEFT JOIN track_playback_state p ON p.track_id = t.id
        WHERE e.target_type = ? AND e.target_match_key IN ($placeholders)
          AND e.kind IN ('audio','video')
        GROUP BY e.target_type, e.target_match_key
      ''', args);
      for (final row in aggRows) {
        final key = '${entry.key}\x1f${row['target_match_key']}';
        addedAtByTarget[key] = (row['added_at_ms'] as num?)?.toInt();
        lastPlayedByTarget[key] = (row['last_played_at_ms'] as num?)?.toInt();
        final firstPath = row['first_path'] as String?;
        if (firstPath != null && firstPath.isNotEmpty) {
          firstPathByTarget[key] = firstPath;
        }
      }
    }
  }
  final firstPaths = firstPathByTarget.values.toSet();
  final tracks = <String, MusicTrack>{};
  for (final chunk in _stringChunks(firstPaths)) {
    for (final row in _queryTrackRowsSync(
      db,
      paths: chunk,
      includeDeferredDetails: false,
    )) {
      tracks[row['path']! as String] = _trackFromRow(row, null);
    }
  }
  final result = <LibraryWorkIndexRecord>[];
  for (final row in rows) {
    final key = '${row['target_type']}\x1f${row['target_match_key']}';
    result.add(
      _workIndexFromRow(
        row,
        entries: entriesByTarget[key] ?? entries,
        detail: byTarget[key],
        firstTrack: tracks[firstPathByTarget[key]],
        addedAtMs: addedAtByTarget[key],
        lastPlayedAtMs: lastPlayedByTarget[key],
      ),
    );
  }
  return result;
}

String? _firstMediaEntryPath(LibraryWorkIndexRecord work) {
  LibraryWorkEntryRecord? first;
  for (final entry in work.entries) {
    if (entry.kind != 'audio' && entry.kind != 'video') continue;
    if (first == null ||
        entry.sortOrder < first.sortOrder ||
        (entry.sortOrder == first.sortOrder &&
            entry.relativePath.compareTo(first.relativePath) < 0)) {
      first = entry;
    }
  }
  if (first != null) return PathMatcher.normalize(first.sourcePath);
  final trackPath = work.firstTrack?.path;
  return trackPath == null || trackPath.isEmpty ? null : trackPath;
}

Map<String, Set<String>> _groupTargetKeysByType(
  Iterable<(String, String)> targetKeys,
) {
  final byType = <String, Set<String>>{};
  for (final (type, matchKey) in targetKeys) {
    byType.putIfAbsent(type, () => <String>{}).add(matchKey);
  }
  return byType;
}

const _refreshMaterializedWorkDatesSqlPrefix = '''
  UPDATE library_work_index
  SET
    added_at_ms = (
      SELECT MIN(t.scanned_at_ms)
      FROM library_work_entries e
      JOIN tracks t ON t.path = e.source_path
      WHERE e.target_type = library_work_index.target_type
        AND e.target_match_key = library_work_index.target_match_key
        AND e.kind IN ('audio', 'video')
    ),
    last_played_at_ms = (
      SELECT MAX(p.last_played_at_ms)
      FROM library_work_entries e
      JOIN tracks t ON t.path = e.source_path
      JOIN track_playback_state p ON p.track_id = t.id
      WHERE e.target_type = library_work_index.target_type
        AND e.target_match_key = library_work_index.target_match_key
        AND e.kind IN ('audio', 'video')
    )
''';

Future<void> _refreshMaterializedWorkDates(
  DatabaseExecutor db,
  Iterable<(String, String)> targetKeys,
) async {
  for (final entry in _groupTargetKeysByType(targetKeys).entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      await db.rawUpdate('''
        $_refreshMaterializedWorkDatesSqlPrefix
        WHERE target_type = ? AND target_match_key IN ($placeholders)
      ''', args);
    }
  }
}

void _refreshMaterializedWorkDatesSync(
  SyncSqliteDatabase db,
  Iterable<(String, String)> targetKeys,
) {
  for (final entry in _groupTargetKeysByType(targetKeys).entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      db.rawUpdate('''
        $_refreshMaterializedWorkDatesSqlPrefix
        WHERE target_type = ? AND target_match_key IN ($placeholders)
      ''', args);
    }
  }
}

const _insertLibrarySearchFtsKeys = '''
    INSERT INTO library_search_fts_keys (target_type, target_match_key)
    SELECT w.target_type, w.target_match_key
    FROM library_work_index w
  ''';

const _insertLibrarySearchFts = '''
    INSERT INTO library_search_fts (
      rowid, target_type, target_match_key, target_path,
      title, work_title, rj_code, circle_name,
      voice_actors, tags, entry_names
    )
    SELECT
      k.fts_rowid,
      w.target_type,
      w.target_match_key,
      w.target_path,
      w.title || ' ' || w.target_path,
      COALESCE(d.work_title, ''),
      COALESCE(d.rj_code, ''),
      COALESCE(d.circle_name, ''),
      COALESCE((
        SELECT GROUP_CONCAT(va.voice_actor, ' ')
        FROM audio_detail_voice_actors va
        WHERE va.target_type = w.target_type AND va.target_path = w.target_path
      ), ''),
      TRIM(
        COALESCE((
          SELECT GROUP_CONCAT(dt.tag, ' ')
          FROM audio_detail_tags dt
          WHERE dt.target_type = w.target_type AND dt.target_path = w.target_path
        ), '') || ' ' || COALESCE((
          SELECT GROUP_CONCAT(DISTINCT g.tag)
          FROM library_work_entries e
          JOIN tracks t ON t.path = e.source_path
          JOIN track_tags g ON g.track_id = t.id
          WHERE e.target_type = w.target_type
            AND e.target_match_key = w.target_match_key
        ), '')
      ),
      COALESCE((
        SELECT GROUP_CONCAT(e.name || ' ' || e.relative_path, ' ')
        FROM library_work_entries e
        WHERE e.target_type = w.target_type
          AND e.target_match_key = w.target_match_key
          AND e.kind IN ('folder', 'audio', 'video')
      ), '')
    FROM library_work_index w
    JOIN library_search_fts_keys k
      ON k.target_type = w.target_type AND k.target_match_key = w.target_match_key
    LEFT JOIN audio_details d
      ON d.target_type = w.target_type AND d.target_path = w.target_path
  ''';

Future<void> _rebuildLibrarySearchFts(DatabaseExecutor db) async {
  await db.delete('library_search_fts');
  await db.delete('library_search_fts_keys');
  await db.execute(_insertLibrarySearchFtsKeys);
  await db.execute(_insertLibrarySearchFts);
}

Future<void> _refreshLibrarySearchFtsForKeys(
  DatabaseExecutor db,
  Iterable<(String, String)> targetKeys,
) async {
  for (final entry in _groupTargetKeysByType(targetKeys).entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      final keyRows = await db.rawQuery(
        'SELECT fts_rowid FROM library_search_fts_keys '
        'WHERE target_type = ? AND target_match_key IN ($placeholders)',
        args,
      );
      if (keyRows.isNotEmpty) {
        final rowIds = [
          for (final row in keyRows) (row['fts_rowid']! as num).toInt(),
        ];
        await db.rawDelete(
          'DELETE FROM library_search_fts '
          'WHERE rowid IN (${_sqlPlaceholders(rowIds.length)})',
          rowIds,
        );
        await db.rawDelete(
          'DELETE FROM library_search_fts_keys '
          'WHERE target_type = ? AND target_match_key IN ($placeholders)',
          args,
        );
      }
      await db.rawInsert('''
        $_insertLibrarySearchFtsKeys
        WHERE w.target_type = ? AND w.target_match_key IN ($placeholders)
      ''', args);
      await db.rawInsert('''
        $_insertLibrarySearchFts
        WHERE w.target_type = ? AND w.target_match_key IN ($placeholders)
      ''', args);
    }
  }
}

void _refreshLibrarySearchFtsForKeysSync(
  SyncSqliteDatabase db,
  Iterable<(String, String)> targetKeys,
) {
  for (final entry in _groupTargetKeysByType(targetKeys).entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      final keyRows = db.select(
        'SELECT fts_rowid FROM library_search_fts_keys '
        'WHERE target_type = ? AND target_match_key IN ($placeholders)',
        args,
      );
      if (keyRows.isNotEmpty) {
        final rowIds = [
          for (final row in keyRows) (row['fts_rowid']! as num).toInt(),
        ];
        db.rawDelete(
          'DELETE FROM library_search_fts '
          'WHERE rowid IN (${_sqlPlaceholders(rowIds.length)})',
          rowIds,
        );
        db.rawDelete(
          'DELETE FROM library_search_fts_keys '
          'WHERE target_type = ? AND target_match_key IN ($placeholders)',
          args,
        );
      }
      db.rawInsert('''
        $_insertLibrarySearchFtsKeys
        WHERE w.target_type = ? AND w.target_match_key IN ($placeholders)
      ''', args);
      db.rawInsert('''
        $_insertLibrarySearchFts
        WHERE w.target_type = ? AND w.target_match_key IN ($placeholders)
      ''', args);
    }
  }
}

Future<void> _refreshLibrarySearchFtsForTargets(
  DatabaseExecutor db,
  Iterable<(String, String)> targets,
) => _refreshLibrarySearchFtsForKeys(
  db,
  targets.map((target) => (target.$1, PathMatcher.equivalenceKey(target.$2))),
);
