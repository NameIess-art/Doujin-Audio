part of 'app_database.dart';

extension AppDatabaseLibraryEntries on AppDatabase {
  // ---- Library entries ----

  Future<Iterable<LibraryEntryRecord>> loadAllLibraryEntries() {
    // Only typed records cross the worker boundary. Domain conversion remains
    // lazy until the catalog snapshot is built.
    return _runDatabaseReadSync(
      (db) => db
          .select('SELECT * FROM library_entries')
          .map(_libraryEntryFromRow)
          .toList(growable: false),
    );
  }

  Future<List<LibraryEntryRecord>> loadLibraryEntries(String libraryPath) {
    return _runDatabaseReadSync((db) {
      final normalizedLibraryPath = PathMatcher.normalize(libraryPath);
      return db
          .select(
            'SELECT * FROM library_entries WHERE library_path = ?',
            [normalizedLibraryPath],
          )
          .map(_libraryEntryFromRow)
          .toList();
    });
  }

  Future<void> upsertLibraryEntries(
    Iterable<LibraryEntryRecord> entries, {
    int? scanGeneration,
  }) async {
    final entryList = entries.toList(growable: false);
    if (entryList.isEmpty) return;
    await _runDatabaseWriteSync((db) {
      _upsertEntriesSync(db, entryList, scanGeneration: scanGeneration);
    }, transactional: true);
  }

  Future<void> commitLibraryBatch({
    required List<MusicTrack> tracks,
    required Iterable<LibraryEntryRecord> entries,
    required Map<String, String> catalogSettings,
    List<String> removedTrackPaths = const <String>[],
    Map<String, List<String>> removedEntryPaths =
        const <String, List<String>>{},
  }) async {
    final entryList = entries.toList(growable: false);
    final removedTracks = List<String>.of(removedTrackPaths, growable: false);
    final removedEntries = Map<String, List<String>>.of(removedEntryPaths);
    final settings = Map<String, String>.of(catalogSettings);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final restored = await _runDatabaseWriteSync<Set<String>>((db) {
      if (removedTracks.isNotEmpty) {
        _deleteTrackPathsSync(db, removedTracks);
      }
      if (removedEntries.isNotEmpty) {
        for (final entry in removedEntries.entries) {
          _changeLibraryEntryPathsSync(db, entry.key, entry.value);
        }
      }
      final restored = tracks.isEmpty
          ? const <String>{}
          : _upsertCatalogTracksSync(db, tracks, nowMs: nowMs);
      if (entryList.isNotEmpty) {
        _upsertEntriesSync(db, entryList);
      }
      for (final setting in settings.entries) {
        db.insert('app_kv_settings', {
          'key': setting.key,
          'value': setting.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      return restored;
    }, transactional: true);
    if (restored.isNotEmpty) _restoredPlayback.add(restored);
  }

  Future<int> nextLibraryEntryScanGeneration(String libraryPath) {
    return _runDatabaseReadSync((db) {
      final normalizedLibraryPath = PathMatcher.normalize(libraryPath);
      final rows = db.select(
        'SELECT COALESCE(MAX(scan_generation), 0) + 1 AS next_generation '
        'FROM library_entries WHERE library_path = ?',
        [normalizedLibraryPath],
      );
      return (rows.first['next_generation'] as num?)?.toInt() ?? 1;
    });
  }

  Future<void> deleteLibraryEntriesForLibrary(String libraryPath) async {
    await _runDatabaseWriteSync((db) {
      db.delete(
        'library_entries',
        where: 'library_path = ?',
        whereArgs: [PathMatcher.normalize(libraryPath)],
      );
    });
  }

  Future<void> deleteLibraryEntries(
    String libraryPath,
    Iterable<String> paths,
  ) async {
    final pathList = paths.toList(growable: false);
    if (pathList.isEmpty) return;
    await _runDatabaseWriteSync((db) {
      _changeLibraryEntryPathsSync(db, libraryPath, pathList);
    }, transactional: true);
  }

  Future<void> setLibraryEntriesState(
    String libraryPath,
    Iterable<String> entryPaths,
    String state,
  ) async {
    final pathList = entryPaths.toList(growable: false);
    if (pathList.isEmpty) return;
    await _runDatabaseWriteSync((db) {
      _changeLibraryEntryPathsSync(db, libraryPath, pathList, state: state);
    }, transactional: true);
  }
}

void _changeLibraryEntryPathsSync(
  SyncSqliteDatabase db,
  String libraryPath,
  Iterable<String> entryPaths, {
  String? state,
}) {
  final root = PathMatcher.normalize(libraryPath);
  final paths = entryPaths.map(PathMatcher.normalize).toSet().toList();
  for (final chunk in _stringChunks(paths)) {
    final where =
        'library_path = ? AND path IN (${_sqlPlaceholders(chunk.length)})';
    final args = [root, ...chunk];
    if (state == null) {
      db.delete('library_entries', where: where, whereArgs: args);
    } else {
      db.update(
        'library_entries',
        {'state': state},
        where: where,
        whereArgs: args,
      );
    }
  }
}

void _upsertEntriesSync(
  SyncSqliteDatabase db,
  Iterable<LibraryEntryRecord> entries, {
  int? scanGeneration,
}) {
  for (final entry in entries) {
    db.insert(
      'library_entries',
      _libraryEntryToRow(entry, scanGeneration: scanGeneration),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
