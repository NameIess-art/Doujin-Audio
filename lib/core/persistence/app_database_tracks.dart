part of 'app_database.dart';

extension AppDatabaseTracks on AppDatabase {
  // ---- Tracks ----

  Future<List<MusicTrack>> loadAllTracks() {
    return _runDatabaseReadSync((db) {
      final rows = _queryTrackRowsSync(db);
      final tagsByPath = _loadTrackTagsSync(db);
      return rows
          .map((row) => _trackFromRow(row, tagsByPath[row['path'] as String]))
          .toList();
    });
  }

  Future<List<MusicTrack>> loadTracksForRecommendations() {
    // Decode and freeze ranking inputs directly inside the read-only WAL
    // worker isolate to avoid copying raw remote metadata JSON twice.
    return _runDatabaseReadSync((db) {
      final tracks = db.rawQuery('''
        SELECT
          t.path,
          t.display_name,
          t.group_key,
          t.group_title,
          t.group_subtitle,
          t.is_single,
          remote.remote_metadata_json
        FROM tracks t
        LEFT JOIN track_remote_metadata remote ON remote.track_id = t.id
      ''');
      final tags = db.rawQuery(
        'SELECT t.path, g.tag FROM track_tags g '
        'JOIN tracks t ON t.id = g.track_id '
        'ORDER BY g.track_id ASC, g.sort_order ASC',
      );
      return _recommendationTracksFromRows((tracks, tags));
    });
  }

  Future<List<MusicTrack>> loadTrackSummaries() {
    return _runDatabaseReadSync((db) {
      final rows = db.query(
        'tracks',
        columns: [
          'path',
          'display_name',
          'group_key',
          'group_title',
          'group_subtitle',
          'is_single',
          'is_video',
          'duration_ms',
        ],
      );
      return rows.map((row) => _trackSummaryFromRow(row)).toList();
    });
  }

  Future<List<MusicTrack>> loadStartupTracks() {
    return _runDatabaseReadSync((db) {
      final rows = _queryTrackRowsSync(db, includeDeferredDetails: false);
      return _startupTracksFromRows(rows);
    });
  }

  Future<List<MusicTrack>> loadStartupTracksByPath(Set<String> paths) async {
    if (paths.isEmpty) return const [];
    final pathList = paths.toList(growable: false);
    return _runDatabaseReadSync((db) {
      // The full catalog loader reconciles current and legacy exclusions.
      final excluded = db.query(
        'library_entries',
        columns: ['path'],
        where: "state = 'excluded'",
        limit: 1,
      );
      if (excluded.isNotEmpty) return const <MusicTrack>[];
      final rows = _stringChunks(pathList).expand(
        (chunk) => _queryTrackRowsSync(
          db,
          paths: chunk,
          includeDeferredDetails: false,
        ),
      );
      return _startupTracksFromRows(rows);
    });
  }

  Future<MusicTrack?> loadTrackDetail(String path) async {
    return (await loadTrackDetails([path]))[path];
  }

  Future<Map<String, MusicTrack>> loadTrackDetails(
    Iterable<String> paths,
  ) async {
    final uniquePaths = paths.toSet().toList(growable: false);
    if (uniquePaths.isEmpty) return const <String, MusicTrack>{};
    return _runDatabaseReadSync((db) {
      final tracks = <String, MusicTrack>{};
      for (final chunk in _stringChunks(uniquePaths)) {
        final rows = _queryTrackRowsSync(db, paths: chunk);
        if (rows.isEmpty) continue;
        final tags = _loadTrackTagsSync(db, paths: chunk);
        for (final row in rows) {
          final path = row['path'] as String;
          tracks[path] = _trackFromRow(row, tags[path]);
        }
      }
      return tracks.isEmpty ? const <String, MusicTrack>{} : tracks;
    });
  }

  Future<void> saveAllTracks(List<MusicTrack> tracks) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _runDatabaseWriteSync((db) {
      if (tracks.isEmpty) {
        db.delete('tracks');
        return;
      }
      final incomingPaths = <String>{for (final track in tracks) track.path};
      final existingRows = db.select('SELECT path FROM tracks');
      final removedPaths = <String>[
        for (final row in existingRows)
          if (!incomingPaths.contains(row['path'] as String))
            row['path']! as String,
      ];
      if (removedPaths.isNotEmpty) {
        _deleteTrackPathsSync(db, removedPaths);
      }
      for (final track in tracks) {
        _writeTrackSync(db, track, nowMs: nowMs);
      }
    }, transactional: true);
  }

  Future<void> insertTracks(List<MusicTrack> tracks) async {
    await upsertTracks(tracks);
  }

  /// Replaces a complete, authoritative record, including empty tags/metadata.
  /// A startup projection must use the field-scoped or catalog write methods.
  Future<void> upsertTracks(
    List<MusicTrack> tracks, {
    int? scanGeneration,
  }) async {
    if (tracks.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _runDatabaseWriteSync((db) {
      for (final track in tracks) {
        _writeTrackSync(
          db,
          track,
          scanGeneration: scanGeneration,
          nowMs: nowMs,
        );
      }
    }, transactional: true);
  }

  Future<void> upsertCatalogTracks(
    List<MusicTrack> tracks, {
    int? scanGeneration,
  }) async {
    if (tracks.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final restored = await _runDatabaseWriteSync<Set<String>>(
      (db) => _upsertCatalogTracksSync(
        db,
        tracks,
        scanGeneration: scanGeneration,
        nowMs: nowMs,
      ),
      transactional: true,
    );
    if (restored.isNotEmpty) _restoredPlayback.add(restored);
  }

  /// Duration probes and native snapshots only fill an unknown duration.
  Future<void> updateTrackDurations(Map<String, Duration> durations) async {
    if (durations.isEmpty) return;
    final updates = [
      for (final entry in durations.entries)
        (path: entry.key, durationMs: entry.value.inMilliseconds),
    ];
    await _runDatabaseWriteSync((db) {
      for (final item in updates) {
        db.update(
          'tracks',
          {'duration_ms': item.durationMs},
          where: 'path = ? AND duration_ms <= 0',
          whereArgs: [item.path],
        );
      }
    }, transactional: true);
  }

  Future<void> updateTrackManualCoverPaths(Map<String, String> paths) async {
    if (paths.isEmpty) return;
    final entries = paths.entries.toList(growable: false);
    await _runDatabaseWriteSync((db) {
      for (final entry in entries) {
        db.update(
          'tracks',
          {'manual_cover_path': entry.value},
          where: 'path = ?',
          whereArgs: [entry.key],
        );
      }
    }, transactional: true);
  }

  Future<void> updateTrackPlaybackHistory(List<MusicTrack> tracks) async {
    if (tracks.isEmpty) return;
    final updates = [
      for (final track in tracks)
        (
          path: track.path,
          positionMs: track.lastPlayedPosition.inMilliseconds,
          playedAtMs: track.lastPlayedAt?.millisecondsSinceEpoch,
        ),
    ];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _runDatabaseWriteSync((db) {
      for (final item in updates) {
        final played = item.playedAtMs;
        final position = item.positionMs;
        // Seeking while paused edits progress without changing recency.
        db.rawUpdate(
          '''
          UPDATE track_playback_state SET
            progress_updated_at_ms = CASE
              WHEN last_played_at_ms IS NOT ? THEN ?
              WHEN last_played_position_ms != ?
                THEN MAX(?, COALESCE(progress_updated_at_ms, last_played_at_ms, 0) + 1)
              ELSE progress_updated_at_ms END,
            last_played_position_ms = ?, last_played_at_ms = ?
          WHERE track_id = (SELECT id FROM tracks WHERE path = ?)
        ''',
          [played, played, position, nowMs, position, played, item.path],
        );
        if (played != null) {
          db.rawUpdate(
            _advanceWorkPlayedSql,
            [played, played, item.path],
          );
        }
      }
    }, transactional: true);
  }

  Future<void> replaceTrackPaths(Map<String, MusicTrack> replacements) async {
    if (replacements.isEmpty) return;
    final normalizedDestinations = <String>{};
    for (final entry in replacements.entries) {
      if (entry.key.trim().isEmpty || entry.value.path.trim().isEmpty) {
        throw ArgumentError('Track replacement paths must not be empty.');
      }
      if (!normalizedDestinations.add(
        PathMatcher.equivalenceKey(entry.value.path),
      )) {
        throw ArgumentError('Track replacement paths must be unique.');
      }
    }

    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final sources = replacements.keys.toList(growable: false);
        final sourceRows = await _queryTrackRowsForPaths(
          txn,
          'tracks',
          sources,
        );
        final sourceByPath = {
          for (final row in sourceRows) row['path'] as String: row,
        };
        final sourcePaths = sourceByPath.keys.toSet();
        if (sources.any((path) => !sourcePaths.contains(path))) {
          throw StateError('Track replacement source does not exist.');
        }
        final destinations = await _queryTrackRowsForPaths(
          txn,
          'tracks',
          replacements.values.map((track) => track.path).toList(),
        );
        if (destinations.any((row) => !sourcePaths.contains(row['path']))) {
          throw StateError('Track replacement destination already exists.');
        }
        final entryRows = await _queryTrackRowsForPaths(
          txn,
          'library_entries',
          sources.map(PathMatcher.normalize).toList(),
        );
        final replacementsByKey = {
          for (final entry in replacements.entries)
            PathMatcher.equivalenceKey(entry.key): entry.value,
        };
        // Because track_playback_state, track_remote_metadata, and track_tags
        // reference immutable `tracks.id`, updating `tracks` in place preserves
        // every child row with zero data copy. Stage through unique temporary
        // paths first so cyclic swaps (A <-> B) never trip UNIQUE(path).
        final batch = txn.batch();
        for (final entry in replacements.entries) {
          final id = (sourceByPath[entry.key]!['id'] as num).toInt();
          batch.update(
            'tracks',
            {'path': '__rename_tmp_${id}__'},
            where: 'id = ?',
            whereArgs: [id],
          );
        }
        for (final entry in replacements.entries) {
          final sourceRow = sourceByPath[entry.key]!;
          final id = (sourceRow['id'] as num).toInt();
          final track = entry.value;
          batch.update(
            'tracks',
            {
              ..._trackIdentityColumns(track, includeDuration: false),
              'cover_cache_path': track.coverCachePath,
              'lyrics_path': track.lyricsPath,
              'manual_cover_path': track.manualCoverPath,
              'remote_cover_url': track.remoteCoverUrl,
            },
            where: 'id = ?',
            whereArgs: [id],
          );
        }
        for (final row in entryRows) {
          batch.delete(
            'library_entries',
            where: 'library_path = ? AND path = ? AND kind = ?',
            whereArgs: [row['library_path'], row['path'], row['kind']],
          );
        }
        for (final row in entryRows) {
          final track =
              replacementsByKey[PathMatcher.equivalenceKey(
                row['path'] as String,
              )]!;
          batch.insert('library_entries', {
            ...row,
            'path': PathMatcher.normalize(track.path),
            'display_name': track.displayName,
          }, conflictAlgorithm: ConflictAlgorithm.abort);
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<int> nextScanGeneration() {
    return _runDatabaseReadSync((db) {
      final rows = db.select(
        'SELECT COALESCE(MAX(scan_generation), 0) + 1 AS next_generation '
        'FROM tracks',
      );
      return (rows.first['next_generation'] as num?)?.toInt() ?? 1;
    });
  }

  Future<void> markTracksScanned(
    List<MusicTrack> tracks, {
    required int generation,
  }) {
    return upsertCatalogTracks(tracks, scanGeneration: generation);
  }

  Future<void> deleteTracksMissingFromGeneration(int generation) async {
    await _runDatabaseWriteSync((db) {
      // Range predicates use idx_tracks_scan_generation, and ON DELETE
      // CASCADE automatically cleans track_playback_state,
      // track_remote_metadata, and track_tags.
      db.delete(
        'tracks',
        where: 'scan_generation < ? OR scan_generation > ?',
        whereArgs: [generation, generation],
      );
    }, transactional: true);
  }

  Future<void> deleteTracks(List<String> paths) async {
    if (paths.isEmpty) return;
    final pathList = List<String>.of(paths, growable: false);
    await _runDatabaseWriteSync((db) {
      // Use a single DELETE ... WHERE path IN (...) instead of N individual
      // DELETE statements — much faster for large deletions.
      _deleteTrackPathsSync(db, pathList);
    }, transactional: true);
  }
}

void _deleteTrackPathsSync(SyncSqliteDatabase db, List<String> paths) {
  for (final chunk in _stringChunks(paths)) {
    final placeholders = _sqlPlaceholders(chunk.length);
    // ON DELETE CASCADE automatically cleans track_playback_state,
    // track_remote_metadata, and track_tags.
    db.rawDelete('DELETE FROM tracks WHERE path IN ($placeholders)', chunk);
  }
}

Future<List<Map<String, Object?>>> _queryTrackRowsForPaths(
  DatabaseExecutor database,
  String table,
  List<String> paths,
) => _queryWhereIn(database, table, 'path', paths);

Set<String> _upsertCatalogTracksSync(
  SyncSqliteDatabase db,
  List<MusicTrack> tracks, {
  int? scanGeneration,
  required int nowMs,
}) {
  final added = <String>[];
  for (var start = 0; start < tracks.length; start += _sqliteInClauseBatchSize) {
    final chunk = tracks.sublist(
      start,
      (start + _sqliteInClauseBatchSize).clamp(0, tracks.length),
    );
    final placeholders = _sqlPlaceholders(chunk.length);
    final existingRows = db.select(
      'SELECT path, display_name, group_key, group_title, group_subtitle, '
      'is_single, is_video, file_size_bytes, modified_at_ms, duration_ms FROM tracks WHERE path IN ($placeholders)',
      [for (final track in chunk) track.path],
    );
    final existingByPath = <String, Map<String, Object?>>{
      for (final row in existingRows) row['path'] as String: row,
    };
    for (final track in chunk) {
      final previous = existingByPath[track.path];
      if (previous == null) {
        added.add(track.path);
        existingByPath[track.path] = const {};
        _writeTrackSync(
          db,
          track,
          scanGeneration: scanGeneration,
          nowMs: nowMs,
        );
        continue;
      }
      // Catalog scans own names and file metadata, not playback, artwork, or
      // deferred details. In particular, omitted tags/JSON are not deletions.
      final updates = <String, Object?>{
        ..._trackScanColumns(track, scanGeneration: scanGeneration),
      };
      final size = previous['file_size_bytes'];
      final modified = previous['modified_at_ms'];
      final changed = size != null && track.fileSizeBytes != null && size != track.fileSizeBytes ||
          modified != null && track.modifiedAt != null && modified != track.modifiedAt!.millisecondsSinceEpoch;
      if (changed || previous['duration_ms'] == 0 && track.duration > Duration.zero) {
        updates['duration_ms'] = max(0, track.duration.inMilliseconds);
      }
      final core = _trackCoreRow(track)
        ..remove('duration_ms')
        ..remove('path');
      final coreChanged =
          previous['display_name'] != core['display_name'] ||
          previous['group_key'] != core['group_key'] ||
          previous['group_title'] != core['group_title'] ||
          previous['group_subtitle'] != core['group_subtitle'] ||
          previous['is_single'] != core['is_single'] ||
          previous['is_video'] != core['is_video'];
      if (coreChanged) {
        updates.addAll(core);
      }
      db.update('tracks', updates, where: 'path = ?', whereArgs: [track.path]);
    }
  }
  return _restoreScannedPlaybackSync(db, added);
}

const _advanceWorkPlayedSql = '''
  UPDATE library_work_index SET last_played_at_ms = ?
  WHERE (last_played_at_ms IS NULL OR last_played_at_ms < ?)
    AND (target_type, target_match_key) IN (
      SELECT target_type, target_match_key FROM library_work_entries
      WHERE source_path = ?
    )
''';
