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
    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        checkCurrent?.call();
        var batch = txn.batch();
        Future<void> flush() async {
          if (batch.length == 0) return;
          await batch.commit(noResult: true);
          checkCurrent?.call();
          batch = txn.batch();
        }

        void remove(String type, String path) {
          final key = PathMatcher.equivalenceKey(path);
          final args = [type, key];
          for (final table in ['library_work_entries', 'library_work_index']) {
            batch.delete(
              table,
              where: 'target_type = ? AND target_match_key = ?',
              whereArgs: args,
            );
          }
          batch.rawDelete(
            'DELETE FROM library_search_fts '
            'WHERE target_type = ? AND target_match_key = ?',
            args,
          );
        }

        final insertedKeys = <(String, String)>[];
        for (final (type, path) in removed) {
          remove(type, path);
          if (batch.length >= 400) await flush();
        }
        for (final work in records) {
          if (work.targetPath.trim().isEmpty ||
              work.sourceRoot.trim().isEmpty) {
            throw ArgumentError('Prepared work paths must not be empty.');
          }
          remove(work.targetType, work.targetPath);
          final key = PathMatcher.equivalenceKey(work.targetPath);
          insertedKeys.add((work.targetType, key));
          final firstTrackPath = _firstMediaEntryPath(work);
          batch.insert('library_work_index', {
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
            'first_track_path': firstTrackPath,
            'added_at_ms': work.addedAtMs,
            'last_played_at_ms': work.lastPlayedAtMs,
          });
          for (final entry in work.entries) {
            batch.insert('library_work_entries', {
              'target_type': work.targetType,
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
            });
            // Keep channel encoding bounded while the enclosing transaction
            // still publishes all of the prepared works together.
            if (batch.length >= 400) await flush();
          }
          if (batch.length >= 400) await flush();
        }
        await flush();
        if (insertedKeys.isNotEmpty) {
          await _refreshMaterializedWorkDates(txn, insertedKeys);
          await _refreshLibrarySearchFtsForKeys(txn, insertedKeys);
        }
      }),
    );
  }

  Future<bool> updateLibraryWorkCover(
    String type,
    String path, {
    required String coverPath,
    required String? thumbnailPath,
  }) async {
    var count = 0;
    await _runDatabaseWrite((db) async {
      count = await db.update(
        'library_work_index',
        {'cover_path': coverPath, 'thumbnail_path': thumbnailPath},
        where: 'target_type = ? AND target_match_key = ?',
        whereArgs: [type, PathMatcher.equivalenceKey(path)],
      );
    });
    return count != 0;
  }

  Future<LibraryWorkIndexRecord?> loadLibraryWorkIndex(
    String type,
    String path, {
    bool includeEntries = true,
  }) => _runDatabaseRead((db) async {
    final key = PathMatcher.equivalenceKey(path);
    final rows = await db.query(
      'library_work_index',
      where: 'target_type = ? AND target_match_key = ?',
      whereArgs: [type, key],
    );
    if (rows.isEmpty) return null;
    final entries = includeEntries
        ? await db.query(
            'library_work_entries',
            where: 'target_type = ? AND target_match_key = ?',
            whereArgs: [type, key],
            orderBy: 'sort_order, relative_path',
          )
        : const <Map<String, Object?>>[];
    final row = rows.single;
    return (await _hydrateWorkIndexRows(db, [
      row,
    ], entries: entries.map(_workEntryFromRow).toList(growable: false))).single;
  });

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkCards({
    int offset = 0,
    int? limit,
  }) {
    if (offset < 0 || (limit != null && limit < 0)) {
      throw ArgumentError('Work pagination must not be negative.');
    }
    if (limit == 0) return Future.value(const []);
    return _runDatabaseRead((db) async {
      final rows = await db.query(
        'library_work_index',
        orderBy: 'target_type, target_match_key',
        offset: offset == 0 ? null : offset,
        limit: limit ?? (offset > 0 ? -1 : null),
      );
      return _hydrateWorkIndexRows(db, rows);
    });
  }

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkCardsForTargets(
    Iterable<(String, String)> targets,
  ) {
    final ordered = targets
        .map((target) => (target.$1, PathMatcher.equivalenceKey(target.$2)))
        .toList();
    if (ordered.isEmpty) return Future.value(const []);
    return _runDatabaseRead((db) async {
      final rows = <String, Map<String, Object?>>{};
      final byType = <String, List<String>>{};
      for (final (type, path) in ordered) {
        byType.putIfAbsent(type, () => []).add(path);
      }
      for (final entry in byType.entries) {
        for (final chunk in _stringChunks(entry.value.toSet())) {
          final values = await db.query(
            'library_work_index',
            where:
                'target_type = ? AND target_match_key IN (${List.filled(chunk.length, '?').join(',')})',
            whereArgs: [entry.key, ...chunk],
          );
          for (final row in values) {
            rows['${row['target_type']}\x1f${row['target_match_key']}'] = row;
          }
        }
      }
      return _hydrateWorkIndexRows(db, [
        for (final (type, path) in ordered) ?rows['$type\x1f$path'],
      ]);
    });
  }

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkIndexesForTargets(
    Iterable<(String, String)> targets,
  ) {
    final ordered = targets
        .map((target) => (target.$1, PathMatcher.equivalenceKey(target.$2)))
        .toList(growable: false);
    if (ordered.isEmpty) return Future.value(const []);
    return _runDatabaseRead((db) async {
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
          final workRows = await db.query(
            'library_work_index',
            where: 'target_type = ? AND target_match_key IN ($placeholders)',
            whereArgs: args,
          );
          for (final row in workRows) {
            rowsByKey['${row['target_type']}\x1f${row['target_match_key']}'] =
                row;
          }
          if (workRows.isEmpty) continue;
          final entryRows = await db.query(
            'library_work_entries',
            where: 'target_type = ? AND target_match_key IN ($placeholders)',
            whereArgs: args,
            orderBy: 'target_type, target_match_key, sort_order, relative_path',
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
    if (forSearch) {
      return _runDatabaseReadSync((db) {
        final rows = db.query(
          'library_work_index',
          orderBy: 'target_type, target_match_key',
        );
        final entries = db.query(
          'library_work_entries',
          where: "kind IN ('folder','audio','video')",
          orderBy: 'target_type, target_match_key, sort_order, relative_path',
        );
        final byTarget = _groupWorkEntryRows(entries);
        return [
          for (final row in rows)
            _workIndexFromRow(
              row,
              entries:
                  byTarget['${row['target_type']}\x1f${row['target_match_key']}'] ??
                  const [],
            ),
        ];
      });
    }
    return _runDatabaseRead((db) async {
      final rows = await db.query(
        'library_work_index',
        orderBy: 'target_type, target_match_key',
      );
      final entries = await db.query(
        'library_work_entries',
        orderBy: 'target_type, target_match_key, sort_order, relative_path',
      );
      final byTarget = _groupWorkEntryRows(entries);
      return _hydrateWorkIndexRows(db, rows, entriesByTarget: byTarget);
    });
  }

  Future<int> countLibraryWorkCards() => _runDatabaseRead(
    (db) async => sqliteFirstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM library_work_index'),
    )!,
  );

  Future<List<LibraryWorkEntryRecord>> loadLibraryWorkDirectory(
    String type,
    String path, {
    String parentPath = '',
  }) => _runDatabaseRead(
    (db) async => (await db.query(
      'library_work_entries',
      where: 'target_type = ? AND target_match_key = ? AND parent_path = ?',
      whereArgs: [type, PathMatcher.equivalenceKey(path), parentPath],
      orderBy: 'sort_order, relative_path',
    )).map(_workEntryFromRow).toList(growable: false),
  );

  Future<List<LibraryWorkIndexRecord>> loadLibraryWorkPreparationStates() =>
      _runDatabaseRead(
        (db) async => (await db.query(
          'library_work_index',
          orderBy: 'target_type, target_match_key',
        )).map(_workIndexFromRow).toList(growable: false),
      );

  Future<void> clearLibraryWorkIndex() => _runDatabaseWrite(
    (db) => db.transaction((txn) async {
      await txn.delete('library_search_fts');
      await txn.delete('library_work_entries');
      await txn.delete('library_work_index');
    }),
  );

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
      _runDatabaseRead((db) async {
        final rows = await db.rawQuery('''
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

Future<List<LibraryWorkIndexRecord>> _hydrateWorkIndexRows(
  DatabaseExecutor db,
  List<Map<String, Object?>> rows, {
  List<LibraryWorkEntryRecord> entries = const [],
  Map<String, List<LibraryWorkEntryRecord>> entriesByTarget = const {},
}) async {
  if (rows.isEmpty) return const [];
  final details = await _loadAudioDetailRecords(db, [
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
      final placeholders = List.filled(chunk.length, '?').join(',');
      final args = <Object?>[entry.key, ...chunk];
      final aggRows = await db.rawQuery('''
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
    for (final row in await _queryTrackRows(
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

Future<void> _refreshMaterializedWorkDates(
  DatabaseExecutor db,
  Iterable<(String, String)> targetKeys,
) async {
  final byType = <String, Set<String>>{};
  for (final (type, matchKey) in targetKeys) {
    byType.putIfAbsent(type, () => <String>{}).add(matchKey);
  }
  for (final entry in byType.entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      await db.rawUpdate('''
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
        WHERE target_type = ? AND target_match_key IN ($placeholders)
      ''', args);
    }
  }
}

Future<void> _rebuildLibrarySearchFts(DatabaseExecutor db) async {
  await db.delete('library_search_fts');
  await db.execute('''
    INSERT INTO library_search_fts (
      target_type, target_match_key, target_path,
      title, work_title, rj_code, circle_name,
      voice_actors, tags, entry_names
    )
    SELECT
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
    LEFT JOIN audio_details d
      ON d.target_type = w.target_type AND d.target_path = w.target_path
  ''');
}

Future<void> _refreshLibrarySearchFtsForKeys(
  DatabaseExecutor db,
  Iterable<(String, String)> targetKeys,
) async {
  final byType = <String, Set<String>>{};
  for (final (type, matchKey) in targetKeys) {
    byType.putIfAbsent(type, () => <String>{}).add(matchKey);
  }
  for (final entry in byType.entries) {
    for (final chunk in _stringChunks(entry.value)) {
      final placeholders = _sqlPlaceholders(chunk.length);
      final args = <Object?>[entry.key, ...chunk];
      await db.rawDelete(
        'DELETE FROM library_search_fts '
        'WHERE target_type = ? AND target_match_key IN ($placeholders)',
        args,
      );
      await db.rawInsert('''
        INSERT INTO library_search_fts (
          target_type, target_match_key, target_path,
          title, work_title, rj_code, circle_name,
          voice_actors, tags, entry_names
        )
        SELECT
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
        LEFT JOIN audio_details d
          ON d.target_type = w.target_type AND d.target_path = w.target_path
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
