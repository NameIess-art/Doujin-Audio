part of 'app_database.dart';

const _listeningRestoreColumns = {
  'listening_days': 'date, milliseconds',
  'listening_work_days': 'date, work_key, milliseconds',
  'listening_history':
      'work_key, track_path, display_name, group_key, group_title, '
      'group_subtitle, is_single, is_video, duration_ms, remote_cover_url, '
      'cover_cache_path, manual_cover_path, remote_metadata_kind, '
      'extras_json, last_played_at_ms, legacy_order',
  'listening_imports': 'batch_id',
};

// The portable database contains no external audio detail documents.
const _localDurationDocumentSyncKey = 'audio_detail_duration_document_v1';
const _databaseFileSuffixes = <String>['', '-wal', '-shm', '-journal'];

extension AppDatabaseBackup on AppDatabase {
  Future<void> openBeforeRestore() async {
    await _database;
  }

  /// Reads lightweight summary counts from an already-validated backup
  /// database candidate for the pre-restore confirmation dialog.
  Future<
    ({
      int workCount,
      int reviewCount,
      int listeningDays,
      int totalListeningMs,
    })
  >
  inspectBackupPreviewStats(String candidatePath) async {
    final db = await SqliteDatabase.open(candidatePath, readOnly: true);
    try {
      Future<int> queryCount(String sql) async {
        try {
          return sqliteFirstIntValue(await db.rawQuery(sql)) ?? 0;
        } on Object {
          return 0;
        }
      }

      final workCount = await queryCount(
        'SELECT COUNT(DISTINCT group_key) FROM tracks WHERE group_key != \'\'',
      );
      final reviewCount = await queryCount(
        'SELECT COUNT(*) FROM audio_details '
        'WHERE listen_status IS NOT NULL OR user_rating IS NOT NULL '
        'OR TRIM(COALESCE(review_text, \'\')) != \'\'',
      );
      final listeningDays = await queryCount(
        'SELECT COUNT(*) FROM listening_days WHERE milliseconds > 0',
      );
      final totalListeningMs = await queryCount(
        'SELECT COALESCE(SUM(milliseconds), 0) FROM listening_days',
      );
      return (
        workCount: workCount,
        reviewCount: reviewCount,
        listeningDays: listeningDays,
        totalListeningMs: totalListeningMs,
      );
    } finally {
      await db.close();
    }
  }

  Future<File> resolveDatabaseFile({
    Future<String> Function()? databasesPathProvider,
  }) async {
    final directory = Directory(
      await (databasesPathProvider ?? AppDatabase.resolveDatabasesPath)(),
    );
    await directory.create(recursive: true);
    return File(p.join(directory.path, AppDatabase.fileName));
  }

  Future<void> backupDatabaseFiles({
    required File source,
    required File destination,
  }) async {
    await _ensureDistinctDatabaseFiles(source, destination);
    await destination.parent.create(recursive: true);
    await deleteDatabaseFiles(destination);
    for (final suffix in _databaseFileSuffixes) {
      final file = File('${source.path}$suffix');
      if (await file.exists()) {
        await file.copy('${destination.path}$suffix');
      }
    }
  }

  Future<void> deleteDatabaseFiles(File database) async {
    for (final suffix in _databaseFileSuffixes) {
      final file = File('${database.path}$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> replaceDatabaseFile({
    required File candidate,
    required File target,
    @visibleForTesting
    Future<File> Function(File source, String newPath)? renameFile,
  }) async {
    const stagingSuffix = '.restore.part';
    await _ensureDistinctDatabaseFiles(
      candidate,
      target,
      destinationSuffixes: const [..._databaseFileSuffixes, stagingSuffix],
    );
    await target.parent.create(recursive: true);
    await deleteDatabaseFiles(target);
    final doRename =
        renameFile ?? (File source, String newPath) => source.rename(newPath);
    try {
      await doRename(candidate, target.path);
    } on FileSystemException {
      // Cross-volume renames (e.g. EXDEV / ERROR_NOT_SAME_DEVICE) fail on
      // Windows and Android; stage on the destination volume then swap.
      final staged = File('${target.path}$stagingSuffix');
      if (await staged.exists()) await staged.delete();
      try {
        await candidate.copy(staged.path);
        await staged.rename(target.path);
      } catch (_) {
        if (await staged.exists()) await staged.delete();
        rethrow;
      }
      try {
        if (await candidate.exists()) await candidate.delete();
      } on FileSystemException catch (error, stackTrace) {
        AppLogService.warning(
          'backup_restore_candidate_cleanup_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<File> createPortableSnapshot(String outputPath) async {
    final source = await _database;
    final output = File(outputPath);
    if (p.isAbsolute(source.path)) {
      await _ensureDistinctDatabaseFiles(File(source.path), output);
    }
    await output.parent.create(recursive: true);
    if (await output.exists()) await output.delete();
    // Native SQLite VACUUM INTO atomically creates a compact, defragmented
    // standalone snapshot from both file-backed WAL databases and in-memory
    // databases, including FTS5 virtual tables and indexes. For file-backed
    // databases, open a separate read-only connection so VACUUM INTO takes only
    // a WAL read snapshot without blocking behind an active writer transaction.
    if (p.isAbsolute(source.path)) {
      // Open a separate read-write connection (SQLite requires read-write
      // open mode for VACUUM INTO even though VACUUM INTO only takes a WAL
      // read snapshot on the source and writes exclusively to [output.path]).
      final reader = await SqliteDatabase.open(source.path);
      try {
        await reader.execute('VACUUM INTO ?', [output.path]);
      } finally {
        await reader.close();
      }
    } else {
      await source.execute('VACUUM INTO ?', [output.path]);
    }
    final target = await SqliteDatabase.open(
      output.path,
      onConfigure: (db) async {
        // Use rawQuery for PRAGMAs that return a result row on Android SQLite.
        await db.rawQuery('PRAGMA busy_timeout = 5000');
        await db.rawQuery('PRAGMA secure_delete = ON');
        await db.execute('PRAGMA synchronous = NORMAL');
        await db.execute('PRAGMA foreign_keys = ON');
      },
    );
    try {
      await _dropNonAppSchemaTables(target);
      await target.setVersion(AppDatabase.schemaVersion);
      await target.rawQuery('PRAGMA journal_mode = DELETE');
      await _materializeSnapshotSyncLedgers(target);
      await _writePortableDatabaseFlags(target);
      final integrity = await target.rawQuery('PRAGMA integrity_check');
      if (integrity.singleOrNull?['integrity_check'] != 'ok') {
        throw StateError('database_snapshot_integrity_failed');
      }
    } finally {
      await target.close();
    }
    return output;
  }

  Future<int> validateAndMigrateRestoreCandidate(String path) async {
    final inspection = await SqliteDatabase.open(
      path,
      readOnly: true,
    );
    late final int sourceVersion;
    try {
      final versionRows = await inspection.rawQuery('PRAGMA user_version');
      sourceVersion =
          (versionRows.firstOrNull?['user_version'] as num?)?.toInt() ?? -1;
      if (sourceVersion < 1 || sourceVersion > AppDatabase.schemaVersion) {
        throw const FormatException('unsupported_database_schema');
      }
      // Validate tables present in the source version before migration can
      // recreate them and hide data loss.
      await _validateRestoreSchema(inspection, version: sourceVersion);
    } finally {
      await inspection.close();
    }
    final db = await SqliteDatabase.open(
      path,
      version: AppDatabase.schemaVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    try {
      final integrity = await db.rawQuery('PRAGMA integrity_check');
      if (integrity.singleOrNull?['integrity_check'] != 'ok') {
        throw const FormatException('invalid_database');
      }
      if (sourceVersion < AppDatabase.schemaVersion) {
        await _validateRestoreSchema(db);
      }
      final foreignKeyViolations = await db.rawQuery('PRAGMA foreign_key_check');
      if (foreignKeyViolations.isNotEmpty) {
        throw const FormatException('invalid_database');
      }
      await _validateOrRebuildRestoreSearchFts(db);
      await _writePortableDatabaseFlags(db);
      return sourceVersion;
    } finally {
      await db.close();
    }
  }

  Future<void> preserveNewerListeningData({
    required String localPath,
    required String candidatePath,
    required Map<String, String> interestCatalogKeys,
    required bool Function(String local, String? backup) keepLocalInterest,
  }) async {
    final candidate = await SqliteDatabase.open(candidatePath);
    try {
      await candidate.delete(
        'app_kv_settings',
        where: 'key = ?',
        whereArgs: [_crossPlatformSyncDeviceIdKey],
      );
      if (!await _attachReadableRestoreSource(candidate, localPath)) return;
      await candidate.transaction((txn) async {
        final localActivity = await _listeningRecency(txn, 'local_restore');
        final backupActivity = await _listeningRecency(txn, 'main');
        final keepLocalActivity =
            localActivity.lastPlayed > backupActivity.lastPlayed ||
            (localActivity.lastPlayed == backupActivity.lastPlayed &&
                localActivity.totalMs > backupActivity.totalMs);
        final keepLocalHistory =
            localActivity.historyChanged == backupActivity.historyChanged
            ? keepLocalActivity
            : localActivity.historyChanged > backupActivity.historyChanged;
        for (final MapEntry(key: table, value: columns)
            in _listeningRestoreColumns.entries) {
          if (table == 'listening_history'
              ? keepLocalHistory
              : keepLocalActivity) {
            await _replaceTableFromLocalRestore(txn, table, columns);
          }
        }
        if (keepLocalActivity) {
          const ledgerTables = <String, String>{
            'sync_listening_day_ledger': 'device_id, date, milliseconds',
            'sync_listening_work_ledger':
                'device_id, date, work_key, milliseconds',
          };
          final localLedgerTables = (await txn.rawQuery(
            "SELECT name FROM local_restore.sqlite_master WHERE type = 'table' "
            "AND name IN ('sync_listening_day_ledger', 'sync_listening_work_ledger')",
          )).map((row) => row['name'] as String).toSet();
          for (final MapEntry(key: table, value: columns)
              in ledgerTables.entries) {
            await txn.rawDelete('DELETE FROM main.$table');
            if (!localLedgerTables.contains(table)) continue;
            await txn.execute(
              'INSERT INTO main.$table ($columns) '
              'SELECT $columns FROM local_restore.$table',
            );
          }
        }
        if (keepLocalHistory) {
          await txn.rawDelete('DELETE FROM main.sync_listening_history_edits');
          final editsTable = await txn.rawQuery(
            "SELECT 1 FROM local_restore.sqlite_master WHERE type = 'table' "
            "AND name = 'sync_listening_history_edits'",
          );
          if (editsTable.isNotEmpty) {
            await txn.execute(
              'INSERT INTO main.sync_listening_history_edits '
              '(work_key, updated_at_ms, deleted) '
              'SELECT work_key, updated_at_ms, deleted '
              'FROM local_restore.sync_listening_history_edits',
            );
          }
        }
        final localSettings = [
          if (keepLocalActivity) _listeningActivityPlaybackAtKey,
          if (keepLocalHistory) _listeningHistoryEditedAtKey,
        ];
        for (final key in localSettings) {
          await txn.delete(
            'app_kv_settings',
            where: 'key = ?',
            whereArgs: [key],
          );
          await txn.execute(
            'INSERT INTO main.app_kv_settings (key, value) '
            'SELECT key, value FROM local_restore.app_kv_settings WHERE key = ?',
            [key],
          );
        }
        if (keepLocalActivity) {
          await txn.execute(
            'INSERT INTO main.app_kv_settings (key, value) '
            'SELECT key, value FROM local_restore.app_kv_settings WHERE key = ?',
            [_crossPlatformSyncDeviceIdKey],
          );
        }
        if (keepLocalActivity != keepLocalHistory) {
          // The chosen history may omit the latest play in the chosen totals.
          final lastPlayed = keepLocalActivity
              ? localActivity.lastPlayed
              : backupActivity.lastPlayed;
          await txn.insert('app_kv_settings', {
            'key': _listeningActivityPlaybackAtKey,
            'value': lastPlayed.toString(),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        for (final MapEntry(key: key, value: catalogKey)
            in interestCatalogKeys.entries) {
          final local = await _readRestoreSetting(txn, 'local_restore', key);
          if (local == null) continue;
          final backup = await _readRestoreSetting(txn, 'main', key);
          if (keepLocalInterest(local, backup)) {
            await txn.insert('app_kv_settings', {
              'key': key,
              'value': local,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            final catalog = await _readRestoreSetting(
              txn,
              'local_restore',
              catalogKey,
            );
            if (catalog == null) {
              await txn.delete(
                'app_kv_settings',
                where: 'key = ?',
                whereArgs: [catalogKey],
              );
            } else {
              await txn.insert('app_kv_settings', {
                'key': catalogKey,
                'value': catalog,
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
        }
      });
    } finally {
      await candidate.close();
    }
  }

  /// Clears the active sync device ID on a fresh full-restore candidate while
  /// keeping `sync_listening_*_ledger` historical totals intact so the restored
  /// installation mints a distinct device ID without double-counting past hours.
  Future<void> clearActiveSyncDeviceIdInCandidate(String candidatePath) async {
    final candidate = await SqliteDatabase.open(candidatePath);
    try {
      await candidate.delete(
        'app_kv_settings',
        where: 'key = ?',
        whereArgs: [_crossPlatformSyncDeviceIdKey],
      );
    } finally {
      await candidate.close();
    }
  }

  /// Extracts platform-independent sync state and portable ASMR preferences
  /// from an already validated backup SQLite candidate.
  Future<
    ({
      PersistedCrossPlatformSyncSnapshot syncSnapshot,
      String? asmrContentLanguage,
      List<String>? asmrVisibleCategories,
    })
  >
  extractPortableBackupData({
    required String candidatePath,
    required String fallbackDeviceId,
    required Iterable<String> interestSettingKeys,
    String? legacySourceFingerprint,
  }) async {
    final candidate = await SqliteDatabase.open(candidatePath);
    try {
      return await candidate.transaction((txn) async {
        // Native batch identifiers survive in snapshots and remain stable as
        // the same installation appends new usage. The seed row is shared.
        final firstBatch = await txn.query(
          'listening_imports',
          columns: const ['batch_id'],
          where: 'batch_id != ?',
          whereArgs: const ['legacy-history'],
          orderBy: 'rowid',
          limit: 1,
        );
        final batchId = firstBatch.firstOrNull?['batch_id'] as String?;
        final legacyFallbackId = batchId != null
            ? '$fallbackDeviceId:$batchId'
            : await _resolveLegacyBackupOriginIdInTxn(
                txn,
                fallbackDeviceId: fallbackDeviceId,
                legacySourceFingerprint: legacySourceFingerprint,
              );
        final syncSnapshot = await _exportSyncSnapshotInTxn(
          txn,
          generateDeviceId: () => legacyFallbackId,
          interestSettingKeys: interestSettingKeys,
        );
        final langRows = await txn.query(
          'app_kv_settings',
          columns: const ['value'],
          where: 'key = ?',
          whereArgs: const ['asmr_content_language_v1'],
          limit: 1,
        );
        final rawLang = langRows.firstOrNull?['value'] as String?;
        final categoryRows = await txn.query(
          'asmr_visible_categories',
          columns: const ['category'],
          orderBy: 'sort_order ASC',
        );
        final categories = categoryRows
            .map((r) => r['category'] as String?)
            .whereType<String>()
            .where((c) => c.trim().isNotEmpty)
            .toList(growable: false);
        return (
          syncSnapshot: syncSnapshot,
          asmrContentLanguage: (rawLang != null && rawLang.trim().isNotEmpty)
              ? rawLang.trim()
              : null,
          asmrVisibleCategories: categories.isEmpty ? null : categories,
        );
      });
    } finally {
      await candidate.close();
    }
  }

  Future<void> applyPortableBackupDatabaseSettings({
    String? asmrContentLanguage,
    List<String>? asmrVisibleCategories,
  }) async {
    if (asmrContentLanguage == null &&
        (asmrVisibleCategories == null || asmrVisibleCategories.isEmpty)) {
      return;
    }
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final batch = txn.batch();
        if (asmrContentLanguage != null) {
          batch.insert('app_kv_settings', <String, Object?>{
            'key': 'asmr_content_language_v1',
            'value': asmrContentLanguage,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (asmrVisibleCategories != null && asmrVisibleCategories.isNotEmpty) {
          batch.delete('asmr_visible_categories');
          for (var i = 0; i < asmrVisibleCategories.length; i++) {
            batch.insert(
              'asmr_visible_categories',
              <String, Object?>{
                'category': asmrVisibleCategories[i],
                'sort_order': i,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<void> ensureSyncDeviceIdWhenListeningPresent() =>
      _runDatabaseWrite((db) async {
        await db.transaction(_ensureSyncDeviceIdWhenListeningInTxn);
      });
}

Future<void> _ensureDistinctDatabaseFiles(
  File source,
  File destination, {
  List<String> destinationSuffixes = _databaseFileSuffixes,
}) async {
  Future<({String path, String? resolved})> inspect(String path) async {
    final file = File(path);
    // identical() compares symbolic links by their own identity. Follow links
    // first so deleting a target can never remove the source's referent.
    return (
      path: path,
      resolved: await file.exists() ? await file.resolveSymbolicLinks() : null,
    );
  }

  final sources = await Future.wait([
    for (final suffix in _databaseFileSuffixes)
      inspect('${source.absolute.path}$suffix'),
  ]);
  final destinations = await Future.wait([
    for (final suffix in destinationSuffixes)
      inspect('${destination.absolute.path}$suffix'),
  ]);
  for (final from in sources) {
    for (final to in destinations) {
      final fromResolved = from.resolved;
      final toResolved = to.resolved;
      if (PathMatcher.equivalenceEquals(from.path, to.path) ||
          (fromResolved != null &&
              toResolved != null &&
              await FileSystemEntity.identical(fromResolved, toResolved))) {
        throw ArgumentError.value(
          destination.path,
          'destination',
          'Must not alias the source database or its sidecar files',
        );
      }
    }
  }
}

Future<void> _replaceTableFromLocalRestore(
  Transaction txn,
  String table,
  String columns,
) async {
  await txn.rawDelete('DELETE FROM main.$table');
  await txn.execute(
    'INSERT INTO main.$table ($columns) '
    'SELECT $columns FROM local_restore.$table',
  );
}

Future<String?> _ensureSyncDeviceIdWhenListeningInTxn(Transaction txn) async {
  final hasListening =
      (await txn.query('listening_days', limit: 1)).isNotEmpty ||
      (await txn.query('listening_work_days', limit: 1)).isNotEmpty;
  if (!hasListening) return null;
  return _ensureSyncDeviceIdInTxn(txn, _generateSnapshotLedgerUuidV4);
}

Future<void> _materializeSnapshotSyncLedgers(Database target) =>
    target.transaction((txn) async {
      final deviceId = await _ensureSyncDeviceIdWhenListeningInTxn(txn);
      if (deviceId == null) return;
      await _snapshotDayLedgerInTxn(txn, deviceId);
      await _snapshotWorkDayLedgerInTxn(txn, deviceId);
    });

String _generateSnapshotLedgerUuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

Future<void> _dropNonAppSchemaTables(Database target) async {
  final reference = await SqliteDatabase.open(
    inMemoryDatabasePath,
    version: AppDatabase.schemaVersion,
    onCreate: _onCreate,
  );
  late final Set<String> allowed;
  try {
    allowed = (await reference.rawQuery(
      "SELECT name FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    )).map((row) => row['name']! as String).toSet();
  } finally {
    await reference.close();
  }
  final actual = (await target.rawQuery(
    "SELECT name FROM sqlite_master "
    "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
  )).map((row) => row['name']! as String).toList(growable: false);
  for (final name in actual) {
    if (!allowed.contains(name)) {
      final escaped = name.replaceAll('"', '""');
      await target.execute('DROP TABLE IF EXISTS "$escaped"');
    }
  }
}

Future<void> _writePortableDatabaseFlags(Database db) =>
    db.transaction((txn) async {
      final batch = txn.batch();
      batch.update('tracks', {
        'cover_cache_path': null,
      }, where: 'cover_cache_path IS NOT NULL');
      batch.delete(
        'app_kv_settings',
        where: 'key = ?',
        whereArgs: [_localDurationDocumentSyncKey],
      );
      for (final key in const [
        'audio_detail_document_read_only_import_v3',
        'backup_restore_authoritative_v1',
      ]) {
        batch.insert('app_kv_settings', {
          'key': key,
          'value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });

Future<bool> _attachReadableRestoreSource(
  Database candidate,
  String localPath,
) async {
  try {
    if (!await File(localPath).exists()) return false;
    await candidate.execute('ATTACH DATABASE ? AS local_restore', [localPath]);
    final check = await candidate.rawQuery(
      'PRAGMA local_restore.quick_check(1)',
    );
    if (check.singleOrNull?['quick_check'] != 'ok') {
      throw const FormatException('invalid_local_database');
    }
    // An open handle and SQLite integrity check do not guarantee that the
    // local copy still has the tables needed for the optional data merge.
    for (final entry in _listeningRestoreColumns.entries) {
      await candidate.rawQuery(
        'SELECT ${entry.value} FROM local_restore.${entry.key} LIMIT 0',
      );
    }
    await candidate.rawQuery(
      'SELECT key, value FROM local_restore.app_kv_settings LIMIT 0',
    );
    return true;
  } on Exception catch (error, stackTrace) {
    AppLogService.warning(
      'backup_restore_local_data_unavailable',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  }
}

Future<({int lastPlayed, int historyChanged, int totalMs})> _listeningRecency(
  Transaction txn,
  String schema,
) async {
  final row = (await txn.rawQuery(
    'SELECT (SELECT MAX(last_played_at_ms) FROM $schema.listening_history) '
    'AS last_played, (SELECT SUM(milliseconds) FROM $schema.listening_days) '
    'AS total_ms, (SELECT value FROM $schema.app_kv_settings WHERE key = ?) '
    'AS history_edited_at, (SELECT value FROM $schema.app_kv_settings '
    'WHERE key = ?) AS activity_playback_at',
    [_listeningHistoryEditedAtKey, _listeningActivityPlaybackAtKey],
  )).single;
  final lastVisible = (row['last_played'] as int?) ?? -1;
  final historyEdited = int.tryParse(row['history_edited_at'] as String? ?? '');
  final lastRecorded = int.tryParse(
    row['activity_playback_at'] as String? ?? '',
  );
  return (
    lastPlayed: lastRecorded != null && lastRecorded > lastVisible
        ? lastRecorded
        : lastVisible,
    historyChanged: historyEdited != null && historyEdited > lastVisible
        ? historyEdited
        : lastVisible,
    totalMs: (row['total_ms'] as int?) ?? 0,
  );
}

Future<String?> _readRestoreSetting(
  Transaction txn,
  String schema,
  String key,
) async {
  final rows = await txn.rawQuery(
    'SELECT value FROM $schema.app_kv_settings WHERE key = ?',
    [key],
  );
  return rows.singleOrNull?['value'] as String?;
}

Future<String> _resolveLegacyBackupOriginIdInTxn(
  Transaction txn, {
  required String fallbackDeviceId,
  String? legacySourceFingerprint,
}) async {
  String digestTag(String kind, Object payload) {
    final hash = sha256
        .convert(utf8.encode(jsonEncode(payload)))
        .toString()
        .substring(0, 16);
    return '$fallbackDeviceId:$kind:$hash';
  }

  // Never rely on mutable tables (sessions/tracks/history) whose first row can
  // change after deletion or collide across independent installs. When a legacy
  // backup has neither a stored sync device ID nor a native listening_imports
  // batch, identify it strictly by its immutable archive/ledger fingerprint so
  // repeated imports stay idempotent while independent installs do not collide.
  final trimmedFingerprint = legacySourceFingerprint?.trim();
  if (trimmedFingerprint != null && trimmedFingerprint.isNotEmpty) {
    return digestTag('snapshot', trimmedFingerprint);
  }

  final days = await txn.query(
    'listening_days',
    columns: const ['date', 'milliseconds'],
    orderBy: 'date ASC',
  );
  final works = await txn.query(
    'listening_work_days',
    columns: const ['date', 'work_key', 'milliseconds'],
    orderBy: 'date ASC, work_key ASC',
  );
  if (days.isNotEmpty || works.isNotEmpty) {
    return digestTag('ledger', {'days': days, 'works': works});
  }
  return fallbackDeviceId;
}

Future<void> _validateOrRebuildRestoreSearchFts(Database db) async {
  if (await _isValidLibrarySearchFts(db)) {
    // Always rebuild the derived FTS index and key table from the authoritative
    // validated library_work_index so stale or mismatched searchable content
    // cannot survive restore.
    await _rebuildLibrarySearchFts(db);
    return;
  }
  await db.execute('DROP TABLE IF EXISTS library_search_fts');
  await db.execute('DROP TABLE IF EXISTS library_search_fts_keys');
  await _createLibrarySearchFtsTable(db);
  await _rebuildLibrarySearchFts(db);
  if (!await _isValidLibrarySearchFts(db)) {
    throw const FormatException('invalid_database');
  }
}

const _requiredLibrarySearchFtsColumns = <String>{
  'target_type',
  'target_match_key',
  'target_path',
  'title',
  'work_title',
  'rj_code',
  'circle_name',
  'voice_actors',
  'tags',
  'entry_names',
};

Future<bool> _isValidLibrarySearchFts(Database db) async {
  try {
    final rows = await db.rawQuery(
      "SELECT sql FROM sqlite_master "
      "WHERE type = 'table' AND name = 'library_search_fts'",
    );
    final sql = rows.singleOrNull?['sql'] as String?;
    if (sql == null) return false;
    final normalizedSql = sql.toLowerCase();
    if (!RegExp(r'\busing\s+fts5\b').hasMatch(normalizedSql)) return false;
    if (!RegExp(
      r'''tokenize\s*=\s*['"]?trigram['"]?''',
    ).hasMatch(normalizedSql)) {
      return false;
    }
    final columns = await db.rawQuery('PRAGMA table_info("library_search_fts")');
    final actualNames = <String>{
      for (final row in columns)
        if (row['name'] is String) row['name']! as String,
    };
    if (!actualNames.containsAll(_requiredLibrarySearchFtsColumns)) {
      return false;
    }
    await db.rawQuery(
      "SELECT target_type, target_path FROM library_search_fts "
      "WHERE library_search_fts MATCH ? LIMIT 1",
      const ['"abc"'],
    );
    return true;
  } on Object {
    return false;
  }
}

Future<void> _validateRestoreSchema(
  Database candidate, {
  int version = AppDatabase.schemaVersion,
}) async {
  // Derive requirements from the production schema so new persistence tables
  // and constraints cannot silently be omitted from restore validation.
  final reference = await SqliteDatabase.open(
    inMemoryDatabasePath,
    version: AppDatabase.schemaVersion,
    onCreate: _onCreate,
  );
  try {
    final requiredTables = await reference.rawQuery(
      "SELECT name FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    final candidateTables = (await candidate.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    )).map((row) => row['name']).toSet();
    for (final table in requiredTables) {
      final name = table['name']! as String;
      if (version < 32 && name.startsWith('online_subtitle_')) continue;
      if (name == 'library_search_fts_keys') {
        if (version < 31) continue;
      } else if (name.startsWith('library_search_fts_')) {
        // FTS5 shadow tables are managed internally by SQLite.
        continue;
      }
      if (name == 'library_search_fts') {
        if (version < 30) continue;
        if (!candidateTables.contains(name)) {
          throw const FormatException('missing_database_tables');
        }
        // Full FTS5 definition/column/MATCH verification (and derived rebuild
        // from validated work index if incompatible) runs after migration.
        continue;
      }
      if (version < 28 && name.startsWith('work_collection_')) continue;
      if (version < 26 &&
          (name == 'library_work_index' || name == 'library_work_entries')) {
        continue;
      }
      if (version < 24 && name == 'sync_listening_history_edits') continue;
      if (version < 22 && name.startsWith('sync_')) continue;
      if (version < 23 && name == 'sync_work_states') continue;
      if (version < 14 && name.startsWith('listening_')) continue;
      if (version < 6 && name.startsWith('audio_detail_')) continue;
      if (!candidateTables.contains(name)) {
        throw const FormatException('missing_database_tables');
      }
      final actualColumns = await candidate.rawQuery(
        'PRAGMA table_info("$name")',
      );
      final actualByName = {
        for (final column in actualColumns) column['name']: column,
      };
      // Pre-v30 backups may carry the legacy v1-v29 track/listening layouts.
      final legacyTracksLayout =
          version < 30 && !actualByName.containsKey('id');
      final legacyTrackChildLayout =
          version < 30 && !actualByName.containsKey('track_id');
      final legacyListeningLayout =
          version < 30 && actualByName.containsKey('track_json');

      var requiredColumns = await reference.rawQuery(
        'PRAGMA table_info("$name")',
      );
      if (name == 'tracks' && legacyTracksLayout) {
        requiredColumns = requiredColumns
            .where(
              (column) => const {
                'path',
                'display_name',
                'group_key',
                'group_title',
                'group_subtitle',
                'is_single',
                'is_video',
                'duration_ms',
              }.contains(column['name']),
            )
            .map(
              (column) => column['name'] == 'path'
                  ? {...column, 'notnull': 0, 'pk': 1}
                  : column,
            )
            .toList();
      } else if (legacyTrackChildLayout &&
          const {
            'track_playback_state',
            'track_remote_metadata',
            'track_tags',
          }.contains(name)) {
        requiredColumns = requiredColumns
            .map(
              (column) => column['name'] == 'track_id'
                  ? {
                      ...column,
                      'name': 'path',
                      'type': 'TEXT',
                      'notnull': name == 'track_tags' ? 1 : 0,
                    }
                  : column,
            )
            .toList();
      } else if (name == 'listening_history' && legacyListeningLayout) {
        requiredColumns = const [
          {'name': 'work_key', 'type': 'TEXT', 'notnull': 0, 'pk': 1},
          {'name': 'track_json', 'type': 'TEXT', 'notnull': 1, 'pk': 0},
          {'name': 'last_played_at_ms', 'type': 'INTEGER', 'notnull': 1, 'pk': 0},
          {'name': 'legacy_order', 'type': 'INTEGER', 'notnull': 1, 'pk': 0},
        ];
      }
      requiredColumns = requiredColumns.where((column) {
        final columnName = column['name'];
        if (version < 30 &&
            name == 'library_work_index' &&
            const {
              'first_track_path',
              'added_at_ms',
              'last_played_at_ms',
            }.contains(columnName)) {
          return false;
        }
        if (version < 29 &&
            columnName == 'progress_updated_at_ms' &&
            (name == 'track_playback_state' || name == 'sync_track_states')) {
          return false;
        }
        return switch (name) {
          'track_playback_state' =>
            version >= 24 || columnName != 'favorite_updated_at_ms',
          'audio_details' =>
            (version >= 2 || columnName != 'card_cover_path') &&
                (version >= 3 || columnName != 'duration_ms') &&
                (version >= 4 || columnName != 'card_cover_selected') &&
                (version >= 21 ||
                    !const {
                      'listen_status',
                      'user_rating',
                      'review_text',
                      'review_updated_at_ms',
                    }.contains(columnName)),
          'asmr_works' =>
            version >= 21 ||
                !const {
                  'listen_status',
                  'user_rating',
                  'review_text',
                  'review_updated_at_ms',
                }.contains(columnName),
          'asmr_sync_operations' =>
            (version >= 25 || columnName != 'account_key') &&
                (version >= 21 ||
                    !const {
                      'progress',
                      'user_rating',
                      'review_text',
                      'has_review_payload',
                    }.contains(columnName)),
          'sessions' => version >= 7 || columnName != 'is_temporary',
          'session_audio_effects' =>
            (version >= 17 || columnName != 'front_back') &&
                (version >= 33 ||
                    !const {
                      'pitch',
                      'stereo_width',
                      'peak_limiter_enabled',
                      'auto_orbit_enabled',
                      'auto_orbit_speed',
                    }.contains(columnName)),
          'playback_queues' =>
            version >= 16 ||
                !const {'entry_count', 'track_count'}.contains(columnName),
          'playback_queue_entries' || 'playback_queue_entry_tracks' =>
            version >= 19 || columnName != 'path_match_key',
          'time_segment_labels' =>
            (version >= 12 || columnName != 'track_match_key') &&
                (version >= 24 ||
                    (columnName != 'portable_track_key' &&
                        columnName != 'portable_stem_key')),
          _ => true,
        };
      }).toList();
      if (version < 6 && name == 'audio_details') {
        requiredColumns = [
          ...requiredColumns,
          for (final column in ['voice_actors_json', 'tags_json'])
            {'name': column, 'type': 'TEXT', 'notnull': 1, 'pk': 0},
        ];
      }
      if (version < 15 && name == 'asmr_works') {
        requiredColumns = requiredColumns
            .where(
              (column) =>
                  column['name'] != 'work_key' &&
                  column['name'] != 'resources_json',
            )
            .map(
              (column) => column['name'] == 'id'
                  ? {...column, 'notnull': 0, 'pk': 1}
                  : column,
            )
            .toList();
      } else if (version < 15 &&
          const {
            'asmr_work_voice_actors',
            'asmr_work_tags',
            'asmr_work_lists',
          }.contains(name)) {
        requiredColumns = requiredColumns
            .map(
              (column) => column['name'] == 'work_id'
                  ? {...column, 'type': 'INTEGER'}
                  : column,
            )
            .toList();
      }
      for (final required in requiredColumns) {
        final actual = actualByName[required['name']];
        // Defaults can differ after ALTER TABLE migrations, but column types,
        // nullability and primary-key positions must preserve the contract.
        if (actual == null ||
            actual['type'] != required['type'] ||
            actual['notnull'] != required['notnull'] ||
            actual['pk'] != required['pk']) {
          throw const FormatException('invalid_database_columns');
        }
      }
      final requiredPrimaryKey = requiredColumns
          .where((column) => (column['pk']! as int) > 0)
          .length;
      final actualPrimaryKey = actualColumns
          .where((column) => (column['pk']! as int) > 0)
          .length;
      if (requiredPrimaryKey != actualPrimaryKey) {
        throw const FormatException('invalid_database_primary_key');
      }
      final requiredUniqueKeys =
          (version < 15 && name == 'asmr_works') ||
              (name == 'tracks' && legacyTracksLayout) ||
              (legacyTrackChildLayout &&
                  const {
                    'track_playback_state',
                    'track_remote_metadata',
                    'track_tags',
                  }.contains(name))
          ? <String>{}
          : await _restoreUniqueKeys(reference, name);
      final actualUniqueKeys = await _restoreUniqueKeys(candidate, name);
      if (!actualUniqueKeys.containsAll(requiredUniqueKeys)) {
        throw const FormatException('invalid_database_unique_constraints');
      }
      if (version >= 30) {
        final requiredForeignKeys = await _restoreForeignKeys(reference, name);
        final actualForeignKeys = await _restoreForeignKeys(candidate, name);
        if (!setEquals(actualForeignKeys, requiredForeignKeys)) {
          throw const FormatException('invalid_database');
        }
      }
    }
  } finally {
    await reference.close();
  }
}

Future<Set<String>> _restoreForeignKeys(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA foreign_key_list("$table")');
  return {
    for (final row in rows)
      jsonEncode([
        row['table'],
        row['from'],
        row['to'],
        row['on_delete'],
      ]),
  };
}

Future<Set<String>> _restoreUniqueKeys(Database db, String table) async {
  final indexes = await db.rawQuery('PRAGMA index_list("$table")');
  final keys = <String>{};
  for (final index in indexes) {
    if (index['unique'] != 1 || index['partial'] != 0) continue;
    final name = (index['name']! as String).replaceAll('"', '""');
    final columns = await db.rawQuery('PRAGMA index_xinfo("$name")');
    keys.add(
      jsonEncode([
        for (final column in columns)
          if (column['key'] == 1)
            [column['name'], column['desc'], column['coll']],
      ]),
    );
  }
  return keys;
}
