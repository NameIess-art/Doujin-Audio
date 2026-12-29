part of 'app_database.dart';

Future<void> _onCreate(Database db, int version) async {
  await _createTracksTableV30(db);
  await _createTrackDetailTablesV30(db);
  await _createTrackIndexesV30(db);
  await _createSessionsTable(db);
  await _createSessionDetailTables(db);
  await _createQueuePathIndexes(db);
  await _createPlaybackQueueSummary(db);
  await _createAsmrTables(db);
  await _createAsmrAccountOutboxIndex(db);
  await _createAudioDetailsTable(db);
  await _createLibraryEntriesTable(db);
  await _createLibraryWorkIndexTables(db);
  await _createLibrarySearchFtsTable(db);
  await _createTimeSegmentLabelsTable(db);
  await _createTimeSegmentPortableKeys(db);
  await _createListeningTables(db);
  await _createListeningWorkKeyIndex(db);
  await _createSyncTables(db);
  await _createListeningHistoryEditsTable(db);
  await _createPerformanceIndexesV27(db);
  await _createPlaybackSyncIndex(db);
  await _createCollectionTables(db);
  await _createOnlineSubtitles(db);
}

Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
  if (oldVersion >= newVersion) return;
  if (oldVersion < 14 && newVersion >= 14) await _createListeningTables(db);
  if (oldVersion < 2) {
    await _addColumnIfMissing(db, 'audio_details', 'card_cover_path', 'TEXT');
  }
  if (oldVersion < 3) {
    await _addColumnIfMissing(
      db,
      'audio_details',
      'duration_ms',
      'INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (oldVersion < 4) {
    await _addColumnIfMissing(
      db,
      'audio_details',
      'card_cover_selected',
      'INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (oldVersion < 6 && newVersion >= 6) {
    await _migrateAudioDetailsToV6(db);
  }
  if (oldVersion < 7 && newVersion >= 7) {
    await _addColumnIfMissing(
      db,
      'sessions',
      'is_temporary',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      'sessions',
      'retain_in_now_playing',
      'INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (oldVersion < 8 && newVersion >= 8) {
    await _createSessionsTable(db, tableName: 'sessions_v8');
    await db.execute('''
      INSERT INTO sessions_v8 (
        id, track_path, is_temporary, loop_mode,
        created_at_ms, updated_at_ms, last_played_at_ms, sort_order
      )
      SELECT id, track_path, is_temporary, loop_mode,
        created_at_ms, updated_at_ms, last_played_at_ms, sort_order
      FROM sessions
    ''');
    await db.execute('DROP TABLE sessions');
    await db.execute('ALTER TABLE sessions_v8 RENAME TO sessions');
  }
  final tracksAreV30 = await _tableHasColumn(db, 'tracks', 'id');
  if (tracksAreV30) {
    await _createTrackDetailTablesV30(db);
    await _createTrackIndexesV30(db);
  } else {
    await _createLegacyTrackDetailTables(db);
    await _createLegacyTrackIndexes(db);
  }
  await _createSessionDetailTables(db);
  if (oldVersion < 16 && newVersion >= 16) {
    await _createPlaybackQueueSummary(db);
    // Named queues already store the rest of the detached track's queue
    // under its normal entry IDs. Keep the detached occurrence only.
    await db.execute('''
      DELETE FROM playback_queue_entry_tracks
      WHERE entry_id = '__custom_queue__' AND sort_order > 0
        AND session_id IN (SELECT session_id FROM playback_queues)
    ''');
    await db.execute('''
      UPDATE playback_queues SET
        entry_count = (SELECT COUNT(*) FROM playback_queue_entries
          WHERE session_id = playback_queues.session_id),
        track_count = (SELECT COUNT(*) FROM playback_queue_entry_tracks
          WHERE session_id = playback_queues.session_id
            AND entry_id != '__custom_queue__')
    ''');
  }
  if (oldVersion < 17 && newVersion >= 17) {
    await _addColumnIfMissing(
      db,
      'session_audio_effects',
      'front_back',
      'REAL NOT NULL DEFAULT 0.0',
    );
  }
  if (oldVersion < 15 && newVersion >= 15) await _migrateAsmrIdentity(db);
  await _createAsmrTables(db);
  await _createAudioDetailsTable(db);
  await _createLibraryEntriesTable(db);
  await _createTimeSegmentLabelsTable(db);
  if (oldVersion < 12 && newVersion >= 12) {
    await _backfillTimeSegmentMatchKeys(db);
  }
  if (oldVersion < 9 && newVersion >= 9) {
    await db.execute('DROP INDEX IF EXISTS idx_track_scan_generation');
    await db.execute('DROP INDEX IF EXISTS idx_track_playback_last_played');
    await db.execute('DROP INDEX IF EXISTS idx_track_playback_favorite');
  }
  if (oldVersion < 11 && newVersion >= 11) {
    await db.execute('DROP TABLE IF EXISTS browse_snapshots');
    await db.delete(
      'app_kv_settings',
      where: 'key = ?',
      whereArgs: ['browse_page_state_v1'],
    );
  }
  if (oldVersion < 13 && newVersion >= 13) {
    for (final name in [
      'idx_session_playback_session',
      'idx_playback_queue_tracks_entry',
      'idx_audio_details_target',
    ]) {
      await db.execute('DROP INDEX IF EXISTS $name');
    }
  }
  if (oldVersion < 18 && newVersion >= 18) {
    for (final name in [
      'idx_tracks_group_key',
      'idx_tracks_display_name',
      'idx_tracks_last_played_at',
      'idx_tracks_favorite',
      'idx_track_remote_kind',
      'idx_track_tags_tag',
      'idx_library_entries_library',
      'idx_library_entries_state',
    ]) {
      await db.execute('DROP INDEX IF EXISTS $name');
    }
    if (oldVersion >= 14) {
      await db.execute('DROP INDEX IF EXISTS idx_listening_history_recent');
      await _createListeningHistoryIndex(db);
    }
  }
  if (oldVersion < 19 && newVersion >= 19) {
    await _backfillQueuePathKeys(db);
    await _createQueuePathIndexes(db);
  }
  if (oldVersion < 20 && newVersion >= 20) {
    await _repairLegacyJapaneseAsmrResources(db);
  }
  if (oldVersion < 21 && newVersion >= 21) {
    await _addColumnIfMissing(db, 'audio_details', 'listen_status', 'TEXT');
    await _addColumnIfMissing(db, 'audio_details', 'user_rating', 'INTEGER');
    await _addColumnIfMissing(
      db,
      'audio_details',
      'review_text',
      "TEXT NOT NULL DEFAULT ''",
    );
    await _addColumnIfMissing(
      db,
      'audio_details',
      'review_updated_at_ms',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(db, 'asmr_works', 'listen_status', 'TEXT');
    await _addColumnIfMissing(db, 'asmr_works', 'user_rating', 'INTEGER');
    await _addColumnIfMissing(
      db,
      'asmr_works',
      'review_text',
      "TEXT NOT NULL DEFAULT ''",
    );
    await _addColumnIfMissing(
      db,
      'asmr_works',
      'review_updated_at_ms',
      'INTEGER',
    );
    await _addColumnIfMissing(db, 'asmr_sync_operations', 'progress', 'TEXT');
    await _addColumnIfMissing(
      db,
      'asmr_sync_operations',
      'user_rating',
      'INTEGER',
    );
    await _addColumnIfMissing(
      db,
      'asmr_sync_operations',
      'review_text',
      'TEXT',
    );
    await _addColumnIfMissing(
      db,
      'asmr_sync_operations',
      'has_review_payload',
      'INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (oldVersion < 22 && newVersion >= 22) {
    await _createSyncTables(db);
  }
  if (oldVersion < 23 && newVersion >= 23) {
    await _createSyncWorkStatesTable(db);
  }
  if (oldVersion < 24 && newVersion >= 24) {
    await _createListeningHistoryEditsTable(db);
    await _createListeningWorkKeyIndex(db);
    await _addColumnIfMissing(
      db,
      'track_playback_state',
      'favorite_updated_at_ms',
      'INTEGER NOT NULL DEFAULT 0',
    );
    // Existing favorites have no edit timestamp. Seed once instead of changing
    // their version on every playback or export.
    await db.execute('''
      UPDATE track_playback_state SET favorite_updated_at_ms =
        MAX(1, COALESCE(last_played_at_ms, 0))
      WHERE is_favorite = 1 AND favorite_updated_at_ms = 0
    ''');
    await _createTimeSegmentPortableKeys(db);
    await _backfillTimeSegmentPortableKeys(db);
  }
  if (oldVersion < 25 && newVersion >= 25) {
    // Older outbox rows have no recorded owner. Keep them local.
    await _addColumnIfMissing(
      db,
      'asmr_sync_operations',
      'account_key',
      "TEXT NOT NULL DEFAULT ''",
    );
    await _createAsmrAccountOutboxIndex(db);
  }
  if (oldVersion < 26 && newVersion >= 26) {
    await _createLibraryWorkIndexTables(db);
  }
  if (oldVersion < 27 && newVersion >= 27) {
    await _createPerformanceIndexesV27(db);
  }
  if (oldVersion < 28 && newVersion >= 28) {
    await _createCollectionTables(db);
  }
  if (oldVersion < 29 && newVersion >= 29) {
    for (final table in ['track_playback_state', 'sync_track_states']) {
      await _addColumnIfMissing(db, table, 'progress_updated_at_ms', 'INTEGER');
    }
    await db.execute('DROP INDEX IF EXISTS idx_track_playback_sync_active');
    await _createPlaybackSyncIndex(db);
  }
  if (oldVersion < 30 && newVersion >= 30) {
    await _migrateToV30(db);
  }
  if (oldVersion < 31 && newVersion >= 31) {
    await _migrateToV31(db);
  }
  if (oldVersion < 32 && newVersion >= 32) await _createOnlineSubtitles(db);
  if (oldVersion < 33 && newVersion >= 33) {
    await _migrateAudioEffectsV33(db);
  }
}

Future<void> _migrateAudioEffectsV33(Database db) async {
  await _addColumnIfMissing(
    db,
    'session_audio_effects',
    'pitch',
    'REAL NOT NULL DEFAULT 1.0',
  );
  await _addColumnIfMissing(
    db,
    'session_audio_effects',
    'stereo_width',
    'REAL NOT NULL DEFAULT 1.0',
  );
  await _addColumnIfMissing(
    db,
    'session_audio_effects',
    'peak_limiter_enabled',
    'INTEGER NOT NULL DEFAULT 0',
  );
  await _addColumnIfMissing(
    db,
    'session_audio_effects',
    'auto_orbit_enabled',
    'INTEGER NOT NULL DEFAULT 0',
  );
  await _addColumnIfMissing(
    db,
    'session_audio_effects',
    'auto_orbit_speed',
    'REAL NOT NULL DEFAULT 1.0',
  );
}

Future<void> _createOnlineSubtitles(DatabaseExecutor db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS online_subtitle_tracks (
      track_key TEXT PRIMARY KEY, selected_id TEXT,
      offset_ms INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS online_subtitle_files (
      track_key TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL,
      content BLOB NOT NULL, updated_at INTEGER NOT NULL,
      PRIMARY KEY(track_key, id)
    )
  ''');
}

Future<void> _createCollectionTables(Database db) async {
  for (final table in _collectionTables) {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $table (
        kind TEXT NOT NULL,
        id TEXT NOT NULL,
        data TEXT,
        modified INTEGER NOT NULL,
        author TEXT NOT NULL,
        PRIMARY KEY(kind, id)
      )
    ''');
  }
  await db.execute('''
    CREATE TABLE IF NOT EXISTS work_collection_bindings (
      id TEXT PRIMARY KEY,
      data TEXT NOT NULL
    )
  ''');
}

Future<void> _createPerformanceIndexesV27(Database db) async {
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_work_entries_order '
    'ON library_work_entries(target_type, target_match_key, sort_order, relative_path)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_entries_excluded '
    "ON library_entries(state) WHERE state = 'excluded'",
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_asmr_work_lists_work_id '
    'ON asmr_work_lists(work_id)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_asmr_work_voice_actors_order '
    'ON asmr_work_voice_actors(work_id, sort_order)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_asmr_work_tags_order '
    'ON asmr_work_tags(work_id, sort_order)',
  );
  if (await _tableHasColumn(db, 'track_tags', 'track_id')) {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_track_tags_track_order '
      'ON track_tags(track_id, sort_order)',
    );
  } else {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_track_tags_path_order '
      'ON track_tags(path, sort_order)',
    );
  }
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_audio_details_rj_code '
    "ON audio_details(rj_code COLLATE NOCASE) WHERE rj_code != ''",
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_audio_details_listen_status '
    'ON audio_details(listen_status) WHERE listen_status IS NOT NULL',
  );
}

Future<void> _createPlaybackSyncIndex(Database db) async {
  final keyColumn = await _tableHasColumn(db, 'track_playback_state', 'track_id')
      ? 'track_id'
      : 'path';
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_track_playback_sync_active '
    'ON track_playback_state($keyColumn) '
    'WHERE last_played_position_ms > 0 OR last_played_at_ms > 0 '
    'OR favorite_updated_at_ms > 0 OR progress_updated_at_ms > 0 OR is_favorite != 0',
  );
}

Future<void> _createLibraryWorkIndexTables(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS library_work_index (
      target_type TEXT NOT NULL,
      target_path TEXT NOT NULL,
      target_match_key TEXT NOT NULL,
      source_root TEXT NOT NULL,
      title TEXT NOT NULL,
      track_count INTEGER NOT NULL CHECK(track_count >= 0),
      duration_ms INTEGER NOT NULL CHECK(duration_ms >= 0),
      has_subtitle INTEGER NOT NULL,
      cover_path TEXT,
      thumbnail_path TEXT,
      source_fingerprint TEXT NOT NULL,
      preparation_version INTEGER NOT NULL,
      generation INTEGER NOT NULL,
      first_track_path TEXT,
      added_at_ms INTEGER,
      last_played_at_ms INTEGER,
      PRIMARY KEY(target_type, target_match_key)
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_work_index_recent '
    'ON library_work_index(last_played_at_ms DESC)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_work_index_added '
    'ON library_work_index(added_at_ms DESC)',
  );
  await db.execute('''
    CREATE TABLE IF NOT EXISTS library_work_entries (
      target_type TEXT NOT NULL,
      target_match_key TEXT NOT NULL,
      source_path TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      parent_path TEXT NOT NULL,
      name TEXT NOT NULL,
      kind TEXT NOT NULL CHECK(kind IN ('folder','audio','video','text','image')),
      size_bytes INTEGER,
      modified_at_ms INTEGER,
      sort_order INTEGER NOT NULL,
      thumbnail_path TEXT,
      display_path TEXT,
      duration_ms INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(target_type, target_match_key, relative_path)
    )
  ''');
  await db.execute('''
    CREATE INDEX IF NOT EXISTS idx_library_work_entries_parent
    ON library_work_entries(target_type, target_match_key, parent_path, sort_order)
  ''');
  await _createLibraryWorkEntriesSourcePathIndex(db);
}

Future<void> _createLibraryWorkEntriesSourcePathIndex(Database db) => db.execute(
  'CREATE INDEX IF NOT EXISTS idx_library_work_entries_source_path '
  'ON library_work_entries(source_path, target_type, target_match_key)',
);

Future<void> _createLibrarySearchFtsKeysTable(Database db) => db.execute('''
  CREATE TABLE IF NOT EXISTS library_search_fts_keys (
    fts_rowid INTEGER PRIMARY KEY,
    target_type TEXT NOT NULL,
    target_match_key TEXT NOT NULL,
    UNIQUE(target_type, target_match_key)
  )
''');

Future<void> _createLibrarySearchFtsTable(Database db) async {
  await db.execute('''
    CREATE VIRTUAL TABLE IF NOT EXISTS library_search_fts USING fts5(
      target_type UNINDEXED,
      target_match_key UNINDEXED,
      target_path UNINDEXED,
      title,
      work_title,
      rj_code,
      circle_name,
      voice_actors,
      tags,
      entry_names,
      tokenize = 'trigram'
    )
  ''');
  await _createLibrarySearchFtsKeysTable(db);
}

Future<void> _createListeningWorkKeyIndex(Database db) => db.execute(
  'CREATE INDEX IF NOT EXISTS idx_listening_work_days_key_date '
  'ON listening_work_days(work_key, date)',
);

Future<void> _createListeningHistoryEditsTable(Database db) => db.execute('''
  CREATE TABLE IF NOT EXISTS sync_listening_history_edits (
    work_key TEXT PRIMARY KEY,
    updated_at_ms INTEGER NOT NULL,
    deleted INTEGER NOT NULL
  )
''');

Future<void> _createTimeSegmentPortableKeys(Database db) async {
  await _addColumnIfMissing(
    db,
    'time_segment_labels',
    'portable_track_key',
    'TEXT',
  );
  await _addColumnIfMissing(
    db,
    'time_segment_labels',
    'portable_stem_key',
    'TEXT',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_time_segment_labels_portable '
    'ON time_segment_labels(portable_track_key)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_time_segment_labels_portable_stem '
    'ON time_segment_labels(portable_stem_key)',
  );
}

Future<void> _backfillTimeSegmentPortableKeys(Database db) async {
  final rows = await db.query(
    'time_segment_labels',
    columns: ['id', 'track_key'],
  );
  if (rows.isEmpty) return;
  final labels = await _loadTimeSegmentPortableKeys(
    db,
    rows.map((row) => row['track_key']! as String),
  );
  final batch = db.batch();
  for (final row in rows) {
    final identity = labels[row['track_key']];
    if (identity == null) continue;
    batch.update(
      'time_segment_labels',
      _timeSegmentPortableKeyFields(identity),
      where: 'id = ?',
      whereArgs: [row['id']],
    );
  }
  await batch.commit(noResult: true);
}

Future<void> _createSyncTables(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_track_states (
      sync_key TEXT PRIMARY KEY,
      work_key TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      stem_key TEXT NOT NULL,
      position_ms INTEGER NOT NULL DEFAULT 0,
      last_played_at_ms INTEGER,
      progress_updated_at_ms INTEGER,
      is_favorite INTEGER NOT NULL DEFAULT 0,
      favorite_updated_at_ms INTEGER NOT NULL DEFAULT 0,
      updated_at_ms INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_sync_track_states_work '
    'ON sync_track_states(work_key)',
  );
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_listening_day_ledger (
      device_id TEXT NOT NULL,
      date TEXT NOT NULL,
      milliseconds INTEGER NOT NULL,
      PRIMARY KEY(device_id, date)
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_listening_work_ledger (
      device_id TEXT NOT NULL,
      date TEXT NOT NULL,
      work_key TEXT NOT NULL,
      milliseconds INTEGER NOT NULL,
      PRIMARY KEY(device_id, date, work_key)
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_deleted_time_segments (
      id TEXT PRIMARY KEY,
      deleted_at_ms INTEGER NOT NULL
    )
  ''');
  await _createSyncWorkStatesTable(db);
}

Future<void> _createSyncWorkStatesTable(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_work_states (
      work_key TEXT PRIMARY KEY,
      rj_code TEXT NOT NULL DEFAULT '',
      work_title TEXT NOT NULL DEFAULT '',
      circle_name TEXT NOT NULL DEFAULT '',
      voice_actors_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      release_date_ms INTEGER,
      sales_count INTEGER,
      rating REAL,
      detail_updated_at_ms INTEGER NOT NULL DEFAULT 0,
      listen_status TEXT,
      user_rating INTEGER,
      review_text TEXT NOT NULL DEFAULT '',
      review_updated_at_ms INTEGER NOT NULL DEFAULT 0
    )
  ''');
}

Future<void> _createListeningTables(Database db) async {
  await db.execute(
    'CREATE TABLE IF NOT EXISTS listening_days ('
    'date TEXT PRIMARY KEY, milliseconds INTEGER NOT NULL)',
  );
  await db.execute(
    'CREATE TABLE IF NOT EXISTS listening_work_days ('
    'date TEXT NOT NULL, work_key TEXT NOT NULL, milliseconds INTEGER NOT NULL, '
    'PRIMARY KEY(date, work_key))',
  );
  await _createListeningHistoryTableV30(db);
  await _createListeningHistoryIndex(db);
  await db.execute(
    'CREATE TABLE IF NOT EXISTS listening_imports (batch_id TEXT PRIMARY KEY)',
  );
}

Future<void> _createListeningHistoryTableV30(
  Database db, {
  String tableName = 'listening_history',
}) => db.execute('''
  CREATE TABLE IF NOT EXISTS $tableName (
    work_key TEXT PRIMARY KEY,
    track_path TEXT NOT NULL DEFAULT '',
    display_name TEXT NOT NULL DEFAULT '',
    group_key TEXT NOT NULL DEFAULT '',
    group_title TEXT NOT NULL DEFAULT '',
    group_subtitle TEXT NOT NULL DEFAULT '',
    is_single INTEGER NOT NULL DEFAULT 0,
    is_video INTEGER NOT NULL DEFAULT 0,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    remote_cover_url TEXT,
    cover_cache_path TEXT,
    manual_cover_path TEXT,
    remote_metadata_kind TEXT,
    extras_json TEXT,
    last_played_at_ms INTEGER NOT NULL,
    legacy_order INTEGER NOT NULL DEFAULT 0
  )
''');

Future<void> _createListeningHistoryIndex(Database db) => db.execute(
  'CREATE INDEX IF NOT EXISTS idx_listening_history_recent '
  'ON listening_history(last_played_at_ms DESC, legacy_order, work_key)',
);

Future<bool> _tableExists(DatabaseExecutor db, String table) async {
  final rows = await db.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
    [table],
  );
  return rows.isNotEmpty;
}

Future<bool> _tableHasColumn(
  DatabaseExecutor db,
  String table,
  String column,
) async {
  final columns = await db.rawQuery('PRAGMA table_info($table)');
  return columns.any((row) => row['name'] == column);
}

Future<void> _addColumnIfMissing(
  Database db,
  String table,
  String column,
  String definition,
) async {
  final exists = await _tableHasColumn(db, table, column);
  if (exists) return;
  await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
}

Future<void> _createSessionsTable(
  Database db, {
  String tableName = 'sessions',
}) async {
  await db.execute('''
      CREATE TABLE $tableName (
        id TEXT PRIMARY KEY,
        track_path TEXT NOT NULL,
        is_temporary INTEGER NOT NULL DEFAULT 0,
        loop_mode INTEGER NOT NULL,
        created_at_ms INTEGER,
        updated_at_ms INTEGER,
        last_played_at_ms INTEGER,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
}

Future<void> _createTracksTableV30(
  Database db, {
  String tableName = 'tracks',
}) => db.execute('''
  CREATE TABLE IF NOT EXISTS $tableName (
    id INTEGER PRIMARY KEY,
    path TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    group_key TEXT NOT NULL,
    group_title TEXT NOT NULL,
    group_subtitle TEXT NOT NULL,
    is_single INTEGER NOT NULL DEFAULT 0,
    is_video INTEGER NOT NULL DEFAULT 0,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    scanned_at_ms INTEGER,
    file_size_bytes INTEGER,
    modified_at_ms INTEGER,
    scan_generation INTEGER NOT NULL DEFAULT 0,
    cover_cache_path TEXT,
    lyrics_path TEXT,
    manual_cover_path TEXT,
    remote_cover_url TEXT
  )
''');

Future<void> _createTrackDetailTablesV30(
  Database db, {
  String tracksTable = 'tracks',
  String playbackTable = 'track_playback_state',
  String remoteTable = 'track_remote_metadata',
  String tagsTable = 'track_tags',
}) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS $playbackTable (
        track_id INTEGER PRIMARY KEY REFERENCES $tracksTable(id) ON DELETE CASCADE,
        last_played_position_ms INTEGER NOT NULL DEFAULT 0,
        last_played_at_ms INTEGER,
        progress_updated_at_ms INTEGER,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        favorite_updated_at_ms INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS $remoteTable (
        track_id INTEGER PRIMARY KEY REFERENCES $tracksTable(id) ON DELETE CASCADE,
        remote_metadata_kind TEXT,
        remote_metadata_json TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS $tagsTable (
        track_id INTEGER NOT NULL REFERENCES $tracksTable(id) ON DELETE CASCADE,
        tag TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(track_id, tag)
      )
    ''');
}

Future<void> _createTrackIndexesV30(Database db) async {
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_tracks_scan_generation '
    'ON tracks(scan_generation)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_track_tags_track_order '
    'ON track_tags(track_id, sort_order)',
  );
}

Future<void> _createLegacyTrackDetailTables(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS track_scan_info (
        path TEXT PRIMARY KEY,
        scanned_at_ms INTEGER,
        file_size_bytes INTEGER,
        modified_at_ms INTEGER,
        scan_generation INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS track_playback_state (
        path TEXT PRIMARY KEY,
        last_played_position_ms INTEGER NOT NULL DEFAULT 0,
        last_played_at_ms INTEGER,
        progress_updated_at_ms INTEGER,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        favorite_updated_at_ms INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS track_assets (
        path TEXT PRIMARY KEY,
        cover_cache_path TEXT,
        lyrics_path TEXT,
        manual_cover_path TEXT,
        remote_cover_url TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS track_remote_metadata (
        path TEXT PRIMARY KEY,
        remote_metadata_kind TEXT,
        remote_metadata_json TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS track_tags (
        path TEXT NOT NULL,
        tag TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(path, tag)
      )
    ''');
}

Future<void> _createSessionDetailTables(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS session_playback_state (
        session_id TEXT PRIMARY KEY,
        volume REAL NOT NULL DEFAULT 1.0,
        speed REAL NOT NULL DEFAULT 1.0,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        current_queue_index INTEGER NOT NULL DEFAULT 0,
        channel_swap INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS session_audio_effects (
        session_id TEXT PRIMARY KEY,
        skip_silence_enabled INTEGER NOT NULL DEFAULT 0,
        noise_reduction_enabled INTEGER NOT NULL DEFAULT 0,
        volume_normalization_enabled INTEGER NOT NULL DEFAULT 0,
        eq_enabled INTEGER NOT NULL DEFAULT 0,
        eq_preset_id TEXT,
        panning REAL NOT NULL DEFAULT 0.0,
        front_back REAL NOT NULL DEFAULT 0.0,
        pitch REAL NOT NULL DEFAULT 1.0,
        stereo_width REAL NOT NULL DEFAULT 1.0,
        peak_limiter_enabled INTEGER NOT NULL DEFAULT 0,
        auto_orbit_enabled INTEGER NOT NULL DEFAULT 0,
        auto_orbit_speed REAL NOT NULL DEFAULT 1.0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS session_eq_bands (
        session_id TEXT NOT NULL,
        frequency_hz INTEGER NOT NULL,
        gain_db REAL NOT NULL,
        PRIMARY KEY(session_id, frequency_hz)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS playback_queues (
        session_id TEXT PRIMARY KEY,
        name TEXT NOT NULL DEFAULT '',
        color_value INTEGER
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS playback_queue_entries (
        session_id TEXT NOT NULL,
        entry_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        work_root_path TEXT,
        path_match_key TEXT,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(session_id, entry_id)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS playback_queue_entry_tracks (
        session_id TEXT NOT NULL,
        entry_id TEXT NOT NULL,
        track_path TEXT NOT NULL,
        path_match_key TEXT,
        display_name TEXT NOT NULL DEFAULT '',
        group_key TEXT NOT NULL DEFAULT '',
        group_title TEXT NOT NULL DEFAULT '',
        group_subtitle TEXT NOT NULL DEFAULT '',
        is_single INTEGER NOT NULL DEFAULT 0,
        is_video INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        file_size_bytes INTEGER,
        remote_cover_url TEXT,
        remote_metadata_kind TEXT,
        remote_metadata_json TEXT,
        duplicate_index INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(session_id, entry_id, sort_order)
      )
    ''');
  for (final column in <(String, String)>[
    ('display_name', "TEXT NOT NULL DEFAULT ''"),
    ('group_key', "TEXT NOT NULL DEFAULT ''"),
    ('group_title', "TEXT NOT NULL DEFAULT ''"),
    ('group_subtitle', "TEXT NOT NULL DEFAULT ''"),
    ('is_single', 'INTEGER NOT NULL DEFAULT 0'),
    ('is_video', 'INTEGER NOT NULL DEFAULT 0'),
    ('duration_ms', 'INTEGER NOT NULL DEFAULT 0'),
    ('file_size_bytes', 'INTEGER'),
    ('remote_cover_url', 'TEXT'),
    ('remote_metadata_kind', 'TEXT'),
    ('remote_metadata_json', 'TEXT'),
  ]) {
    await _addColumnIfMissing(
      db,
      'playback_queue_entry_tracks',
      column.$1,
      column.$2,
    );
  }
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_sessions_sort_order '
    'ON sessions(sort_order)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_playback_queue_entries_order '
    'ON playback_queue_entries(session_id, sort_order)',
  );
}

Future<void> _createPlaybackQueueSummary(Database db) async {
  for (final column in ['entry_count', 'track_count']) {
    await _addColumnIfMissing(
      db,
      'playback_queues',
      column,
      'INTEGER NOT NULL DEFAULT 0',
    );
  }
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_queue_tracks_session_path '
    'ON playback_queue_entry_tracks(session_id, track_path)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_queue_tracks_content_uri '
    "ON playback_queue_entry_tracks(track_path) WHERE track_path >= 'content://' "
    "AND track_path < 'content:/0'",
  );
}

Future<void> _createLegacyTrackIndexes(Database db) => db.execute(
  'CREATE INDEX IF NOT EXISTS idx_tracks_scan_generation '
  'ON track_scan_info(scan_generation)',
);

Future<void> _createAsmrTables(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS app_kv_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_works (
        work_key TEXT PRIMARY KEY,
        id INTEGER NOT NULL,
        resources_json TEXT,
        title TEXT NOT NULL DEFAULT '',
        circle_name TEXT NOT NULL DEFAULT '',
        source_id TEXT NOT NULL DEFAULT '',
        source_type TEXT NOT NULL DEFAULT '',
        source_url TEXT NOT NULL DEFAULT '',
        cover_url TEXT NOT NULL DEFAULT '',
        thumbnail_url TEXT NOT NULL DEFAULT '',
        main_cover_url TEXT NOT NULL DEFAULT '',
        release_date_ms INTEGER,
        create_date_ms INTEGER,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        dl_count INTEGER NOT NULL DEFAULT 0,
        review_count INTEGER NOT NULL DEFAULT 0,
        rating REAL NOT NULL DEFAULT 0,
        has_subtitle INTEGER NOT NULL DEFAULT 0,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        listen_status TEXT,
        user_rating INTEGER,
        review_text TEXT NOT NULL DEFAULT '',
        review_updated_at_ms INTEGER
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_work_voice_actors (
        work_id TEXT NOT NULL,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(work_id, name)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_work_tags (
        work_id TEXT NOT NULL,
        tag TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(work_id, tag)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_work_lists (
        list_type TEXT NOT NULL,
        work_id TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(list_type, work_id)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_visible_categories (
        category TEXT PRIMARY KEY,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS asmr_sync_operations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        work_id INTEGER NOT NULL,
        source_id TEXT NOT NULL DEFAULT '',
        created_at_ms INTEGER NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0,
        progress TEXT,
        user_rating INTEGER,
        review_text TEXT,
        has_review_payload INTEGER NOT NULL DEFAULT 0,
        account_key TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_asmr_work_lists_type_order '
    'ON asmr_work_lists(list_type, sort_order)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_asmr_sync_operations_order '
    'ON asmr_sync_operations(sort_order)',
  );
}

Future<void> _createAsmrAccountOutboxIndex(Database db) => db.execute(
  'CREATE INDEX IF NOT EXISTS idx_asmr_outbox_account_order '
  'ON asmr_sync_operations(account_key, sort_order)',
);

Future<void> _createAudioDetailsTable(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS audio_details (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        rj_code TEXT NOT NULL DEFAULT '',
        work_title TEXT NOT NULL DEFAULT '',
        circle_name TEXT NOT NULL DEFAULT '',
        card_cover_path TEXT,
        card_cover_selected INTEGER NOT NULL DEFAULT 0,
        release_date_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        sales_count INTEGER,
        rating REAL,
        listen_status TEXT,
        user_rating INTEGER,
        review_text TEXT NOT NULL DEFAULT '',
        review_updated_at_ms INTEGER NOT NULL DEFAULT 0,
        created_at_ms INTEGER NOT NULL DEFAULT 0,
        updated_at_ms INTEGER NOT NULL DEFAULT 0,
        UNIQUE(target_type, target_path)
      )
    ''');
  await _createAudioDetailValueTables(db);
}

Future<void> _createAudioDetailValueTables(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS audio_detail_voice_actors (
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        voice_actor TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(target_type, target_path, voice_actor)
      )
    ''');
  await db.execute('''
      CREATE TABLE IF NOT EXISTS audio_detail_tags (
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        tag TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(target_type, target_path, tag)
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_audio_detail_voice_actors_target '
    'ON audio_detail_voice_actors(target_type, target_path, sort_order)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_audio_detail_tags_target '
    'ON audio_detail_tags(target_type, target_path, sort_order)',
  );
}

Future<void> _migrateAudioDetailsToV6(Database db) async {
  final columns = await db.rawQuery('PRAGMA table_info(audio_details)');
  final hasLegacyLists = columns.any(
    (row) => row['name'] == 'voice_actors_json',
  );
  if (!hasLegacyLists) {
    await _createAudioDetailValueTables(db);
    await db.execute('DROP TABLE IF EXISTS audio_detail_backup_sync');
    return;
  }

  final legacyRows = await db.query('audio_details');
  await _createAudioDetailValueTables(db);
  for (final row in legacyRows) {
    final targetType = row['target_type'] as String;
    final targetPath = row['target_path'] as String;
    final voiceActors = _decodeLegacyAudioDetailList(row['voice_actors_json']);
    final tags = _decodeLegacyAudioDetailList(row['tags_json']);
    for (var index = 0; index < voiceActors.length; index++) {
      await db.insert('audio_detail_voice_actors', <String, Object?>{
        'target_type': targetType,
        'target_path': targetPath,
        'voice_actor': voiceActors[index],
        'sort_order': index,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    for (var index = 0; index < tags.length; index++) {
      await db.insert('audio_detail_tags', <String, Object?>{
        'target_type': targetType,
        'target_path': targetPath,
        'tag': tags[index],
        'sort_order': index,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  await db.execute('ALTER TABLE audio_details RENAME TO audio_details_v5');
  await _createAudioDetailsTable(db);
  await db.execute('''
      INSERT INTO audio_details (
        id, target_type, target_path, rj_code, work_title, circle_name,
        card_cover_path, card_cover_selected, release_date_ms, duration_ms,
        sales_count, rating, created_at_ms, updated_at_ms
      )
      SELECT
        id, target_type, target_path, rj_code, work_title, circle_name,
        card_cover_path, card_cover_selected, release_date_ms, duration_ms,
        sales_count, rating, created_at_ms, updated_at_ms
      FROM audio_details_v5
    ''');
  await db.execute('DROP TABLE audio_details_v5');
  await db.execute('DROP TABLE IF EXISTS audio_detail_backup_sync');
}

List<String> _decodeLegacyAudioDetailList(Object? value) {
  if (value is! String || value.trim().isEmpty) return const <String>[];
  try {
    final decoded = json.decode(value);
    if (decoded is! List) return const <String>[];
    final seen = <String>{};
    final values = <String>[];
    for (final item in decoded.whereType<String>()) {
      final normalized = item.trim();
      if (normalized.isNotEmpty && seen.add(normalized)) values.add(normalized);
    }
    return values;
  } on Object catch (error, stackTrace) {
    AppLogService.warning(
      'audio_detail_v6_list_migration_warning',
      error: error,
      stackTrace: stackTrace,
    );
    return const <String>[];
  }
}

Future<void> _createLibraryEntriesTable(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS library_entries (
        library_path TEXT NOT NULL,
        path TEXT NOT NULL,
        kind TEXT NOT NULL,
        state TEXT NOT NULL DEFAULT 'active',
        parent_path TEXT,
        display_name TEXT NOT NULL DEFAULT '',
        group_key TEXT NOT NULL DEFAULT '',
        group_title TEXT NOT NULL DEFAULT '',
        group_subtitle TEXT NOT NULL DEFAULT '',
        is_single INTEGER NOT NULL DEFAULT 0,
        is_video INTEGER NOT NULL DEFAULT 0,
        scanned_at_ms INTEGER,
        file_size_bytes INTEGER,
        modified_at_ms INTEGER,
        scan_generation INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(library_path, path, kind)
      )
    ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_entries_path '
    'ON library_entries(path)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_entries_scan_generation '
    'ON library_entries(library_path, scan_generation)',
  );
}

Future<void> _createTimeSegmentLabelsTable(Database db) async {
  await db.execute('''
      CREATE TABLE IF NOT EXISTS time_segment_labels (
        id TEXT PRIMARY KEY,
        track_key TEXT NOT NULL,
        track_match_key TEXT NOT NULL,
        name TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        color_value INTEGER NOT NULL,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      )
    ''');
  await _addColumnIfMissing(
    db,
    'time_segment_labels',
    'track_match_key',
    "TEXT NOT NULL DEFAULT ''",
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_time_segment_labels_track '
    'ON time_segment_labels(track_key, start_ms, created_at_ms)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_time_segment_labels_match '
    'ON time_segment_labels(track_match_key, start_ms, created_at_ms)',
  );
}

Future<void> _backfillTimeSegmentMatchKeys(Database db) async {
  while (true) {
    final rows = await db.query(
      'time_segment_labels',
      columns: ['id', 'track_key'],
      where: "track_match_key = ''",
      limit: 500,
    );
    if (rows.isEmpty) return;
    final batch = db.batch();
    for (final row in rows) {
      batch.update(
        'time_segment_labels',
        {
          'track_match_key': PathMatcher.equivalenceKey(
            row['track_key'] as String,
          ),
        },
        where: 'id = ?',
        whereArgs: [row['id']],
      );
    }
    await batch.commit(noResult: true);
  }
}

Future<void> _backfillQueuePathKeys(Database db) async {
  for (final (table, pathColumn) in const [
    ('playback_queue_entries', 'work_root_path'),
    ('playback_queue_entry_tracks', 'track_path'),
  ]) {
    await _addColumnIfMissing(db, table, 'path_match_key', 'TEXT');
    int? lastRow;
    while (true) {
      final rows = await db.query(
        table,
        columns: ['rowid', pathColumn],
        where:
            '$pathColumn IS NOT NULL'
            '${lastRow == null ? '' : ' AND rowid > ?'}',
        whereArgs: lastRow == null ? null : [lastRow],
        orderBy: 'rowid',
        limit: 500,
      );
      if (rows.isEmpty) break;
      final batch = db.batch();
      for (final row in rows) {
        if (_queuePathMatchKey(row[pathColumn] as String) case final key?) {
          batch.update(
            table,
            {'path_match_key': key},
            where: 'rowid = ?',
            whereArgs: [row['rowid']],
          );
        }
      }
      await batch.commit(noResult: true);
      lastRow = rows.last['rowid'] as int;
    }
  }
}

Future<void> _createQueuePathIndexes(Database db) async {
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_queue_work_path_match '
    'ON playback_queue_entries(path_match_key) WHERE work_root_path IS NOT NULL',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_queue_track_path_match '
    'ON playback_queue_entry_tracks(path_match_key)',
  );
}

Future<void> _migrateAsmrIdentity(Database db) async {
  final columns = await db.rawQuery('PRAGMA table_info(asmr_works)');
  if (columns.isEmpty || columns.any((row) => row['name'] == 'work_key')) {
    return;
  }
  final works = await db.query('asmr_works');
  final actors = await db.query('asmr_work_voice_actors');
  final tags = await db.query('asmr_work_tags');
  final lists = await db.query('asmr_work_lists', orderBy: 'sort_order ASC');
  final keys = <int, String>{
    for (final work in works)
      work['id'] as int: asmrLegacyWorkKey(
        work['source_id'] as String? ?? '',
        work['id'] as int,
      ),
  };
  for (final table in [
    'asmr_work_voice_actors',
    'asmr_work_tags',
    'asmr_work_lists',
    'asmr_works',
  ]) {
    await db.execute('DROP TABLE $table');
  }
  await _createAsmrTables(db);
  final batch = db.batch();
  for (final work in works) {
    final id = work['id'] as int;
    batch.insert('asmr_works', {
      ...work,
      'work_key': keys[id],
      'resources_json': jsonEncode([
        {
          'source': 'asmrOne',
          'id': id,
          'code': work['source_id'] ?? '',
          'pageUrl': work['source_url'] ?? '',
        },
      ]),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }
  for (final entry in [
    ('asmr_work_voice_actors', actors),
    ('asmr_work_tags', tags),
    ('asmr_work_lists', lists),
  ]) {
    for (final row in entry.$2) {
      final key = keys[row['work_id']];
      if (key == null) continue;
      batch.insert(entry.$1, {
        ...row,
        'work_id': key,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }
  await batch.commit(noResult: true);
}

Future<void> _repairLegacyJapaneseAsmrResources(Database db) async {
  final works = await db.query(
    'asmr_works',
    columns: ['work_key', 'id', 'source_id', 'source_url', 'resources_json'],
    where: "source_type = 'jp-asmr' AND resources_json IS NOT NULL",
  );
  for (final work in works) {
    final id = work['id'];
    final code = work['source_id'];
    final pageUrl = work['source_url'];
    final resources = (jsonDecode(work['resources_json'] as String) as List)
        .cast<Map<String, dynamic>>();
    // The v15 migration copied these three fields into an ASMR.ONE resource.
    final mislabeled = resources
        .where(
          (resource) =>
              resource['source'] == 'asmrOne' &&
              resource['id'] == id &&
              resource['code'] == code &&
              resource['pageUrl'] == pageUrl,
        )
        .toSet();
    if (mislabeled.isEmpty) continue;
    final hasJapaneseResource = resources.any(
      (resource) =>
          resource['source'] == 'japaneseAsmr' && resource['id'] == id,
    );
    final repaired = [
      for (final resource in resources)
        if (!mislabeled.contains(resource))
          resource
        else if (!hasJapaneseResource)
          {...resource, 'source': 'japaneseAsmr'},
    ];
    final workKey = work['work_key'];
    await db.update(
      'asmr_works',
      {'resources_json': jsonEncode(repaired)},
      where: 'work_key = ?',
      whereArgs: [workKey],
    );
    final one = repaired.where((resource) => resource['source'] == 'asmrOne');
    if (!one.any((resource) => resource['id'] == id)) {
      await db.delete(
        'asmr_sync_operations',
        where: 'work_id = ? AND source_id = ?',
        whereArgs: [id, code],
      );
    }
    if (workKey != 'source:asmrOne:$id' || one.isNotEmpty) continue;
    final newKey = 'source:japaneseAsmr:$id';
    final updated = await db.update(
      'asmr_works',
      {'work_key': newKey},
      where: 'work_key = ?',
      whereArgs: [workKey],
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    if (updated == 0) continue;
    for (final table in [
      'asmr_work_lists',
      'asmr_work_tags',
      'asmr_work_voice_actors',
    ]) {
      await db.update(
        table,
        {'work_id': newKey},
        where: 'work_id = ?',
        whereArgs: [workKey],
      );
    }
  }
}

Future<void> _migrateToV30(Database db) async {
  // 1. Consolidate 1:1 track_scan_info + track_assets into `tracks` with an
  // integer `id` surrogate key, and switch child tables to INTEGER FKs with
  // ON DELETE CASCADE.
  if (!await _tableHasColumn(db, 'tracks', 'id')) {
    final hasScanInfo = await _tableExists(db, 'track_scan_info');
    final hasAssets = await _tableExists(db, 'track_assets');
    final hasPlayback = await _tableExists(db, 'track_playback_state');
    final hasRemote = await _tableExists(db, 'track_remote_metadata');
    final hasTags = await _tableExists(db, 'track_tags');

    await _createTracksTableV30(db, tableName: 'tracks_v30');
    await db.execute('''
      INSERT INTO tracks_v30 (
        path, display_name, group_key, group_title, group_subtitle,
        is_single, is_video, duration_ms,
        scanned_at_ms, file_size_bytes, modified_at_ms, scan_generation,
        cover_cache_path, lyrics_path, manual_cover_path, remote_cover_url
      )
      SELECT
        t.path,
        t.display_name,
        t.group_key,
        t.group_title,
        t.group_subtitle,
        t.is_single,
        t.is_video,
        t.duration_ms,
        ${hasScanInfo ? 's.scanned_at_ms' : 'NULL'},
        ${hasScanInfo ? 's.file_size_bytes' : 'NULL'},
        ${hasScanInfo ? 's.modified_at_ms' : 'NULL'},
        ${hasScanInfo ? 'COALESCE(s.scan_generation, 0)' : '0'},
        ${hasAssets ? 'a.cover_cache_path' : 'NULL'},
        ${hasAssets ? 'a.lyrics_path' : 'NULL'},
        ${hasAssets ? 'a.manual_cover_path' : 'NULL'},
        ${hasAssets ? 'a.remote_cover_url' : 'NULL'}
      FROM tracks t
      ${hasScanInfo ? 'LEFT JOIN track_scan_info s ON s.path = t.path' : ''}
      ${hasAssets ? 'LEFT JOIN track_assets a ON a.path = t.path' : ''}
      ORDER BY t.rowid
    ''');

    await db.execute('DROP TABLE IF EXISTS track_scan_info');
    await db.execute('DROP TABLE IF EXISTS track_assets');
    await db.execute('DROP TABLE tracks');
    await db.execute('ALTER TABLE tracks_v30 RENAME TO tracks');

    if (hasPlayback) {
      await db.execute(
        'ALTER TABLE track_playback_state RENAME TO track_playback_state_legacy',
      );
    }
    if (hasRemote) {
      await db.execute(
        'ALTER TABLE track_remote_metadata RENAME TO track_remote_metadata_legacy',
      );
    }
    if (hasTags) {
      await db.execute('ALTER TABLE track_tags RENAME TO track_tags_legacy');
    }

    await _createTrackDetailTablesV30(db);

    if (hasPlayback) {
      final hasFavTs = await _tableHasColumn(
        db,
        'track_playback_state_legacy',
        'favorite_updated_at_ms',
      );
      final hasProgTs = await _tableHasColumn(
        db,
        'track_playback_state_legacy',
        'progress_updated_at_ms',
      );
      await db.execute('''
        INSERT INTO track_playback_state (
          track_id, last_played_position_ms, last_played_at_ms,
          progress_updated_at_ms, is_favorite, favorite_updated_at_ms
        )
        SELECT
          t.id,
          COALESCE(p.last_played_position_ms, 0),
          p.last_played_at_ms,
          ${hasProgTs ? 'p.progress_updated_at_ms' : 'NULL'},
          COALESCE(p.is_favorite, 0),
          ${hasFavTs ? 'COALESCE(p.favorite_updated_at_ms, 0)' : '0'}
        FROM track_playback_state_legacy p
        JOIN tracks t ON t.path = p.path
      ''');
      await db.execute('DROP TABLE track_playback_state_legacy');
    }

    if (hasRemote) {
      await db.execute('''
        INSERT INTO track_remote_metadata (
          track_id, remote_metadata_kind, remote_metadata_json
        )
        SELECT
          t.id,
          r.remote_metadata_kind,
          r.remote_metadata_json
        FROM track_remote_metadata_legacy r
        JOIN tracks t ON t.path = r.path
        WHERE r.remote_metadata_kind IS NOT NULL
           OR r.remote_metadata_json IS NOT NULL
      ''');
      await db.execute('DROP TABLE track_remote_metadata_legacy');
    }

    if (hasTags) {
      await db.execute('''
        INSERT INTO track_tags (track_id, tag, sort_order)
        SELECT t.id, g.tag, COALESCE(g.sort_order, 0)
        FROM track_tags_legacy g
        JOIN tracks t ON t.path = g.path
      ''');
      await db.execute('DROP TABLE track_tags_legacy');
    }

    await db.execute('DROP INDEX IF EXISTS idx_track_tags_path_order');
    await db.execute('DROP INDEX IF EXISTS idx_track_playback_sync_active');
    await _createTrackIndexesV30(db);
    await _createPlaybackSyncIndex(db);
  }

  // 2. Slim `listening_history` from full track_json blobs into structured
  // columns with optional sparse extras_json.
  if (await _tableHasColumn(db, 'listening_history', 'track_json')) {
    final legacyRows = await db.query('listening_history');
    await db.execute('DROP TABLE listening_history');
    await _createListeningHistoryTableV30(db);
    await _createListeningHistoryIndex(db);
    if (legacyRows.isNotEmpty) {
      const chunkSize = 400;
      for (var i = 0; i < legacyRows.length; i += chunkSize) {
        final batch = db.batch();
        final end = (i + chunkSize).clamp(0, legacyRows.length);
        for (var index = i; index < end; index++) {
          batch.insert(
            'listening_history',
            _listeningHistoryRowFromLegacyJson(legacyRows[index]),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      }
    }
  }

  // 3. Materialize first_track_path, added_at_ms, last_played_at_ms on
  // `library_work_index` for O(1) cold-start paginated card loading.
  await _addColumnIfMissing(
    db,
    'library_work_index',
    'first_track_path',
    'TEXT',
  );
  await _addColumnIfMissing(
    db,
    'library_work_index',
    'added_at_ms',
    'INTEGER',
  );
  await _addColumnIfMissing(
    db,
    'library_work_index',
    'last_played_at_ms',
    'INTEGER',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_work_index_recent '
    'ON library_work_index(last_played_at_ms DESC)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_library_work_index_added '
    'ON library_work_index(added_at_ms DESC)',
  );
  await db.execute('''
    UPDATE library_work_index
    SET
      first_track_path = (
        SELECT e.source_path FROM library_work_entries e
        WHERE e.target_type = library_work_index.target_type
          AND e.target_match_key = library_work_index.target_match_key
          AND e.kind IN ('audio', 'video')
        ORDER BY e.sort_order, e.relative_path
        LIMIT 1
      ),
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
  ''');

  // 4. Create & populate FTS5 trigram full-text search index.
  await _createLibrarySearchFtsTable(db);
  await _rebuildLibrarySearchFts(db);
}

Future<void> _migrateToV31(Database db) async {
  // 1. Covering index on library_work_entries(source_path, ...) so playback
  // history updates resolve affected works without scanning library_work_index.
  await _createLibraryWorkEntriesSourcePathIndex(db);

  // 2. Maintain a compact (target_type, target_match_key) -> fts_rowid lookup
  // table so incremental FTS5 updates/deletes use O(log N) rowid probes
  // instead of scanning UNINDEXED columns in library_search_fts_content.
  await _createLibrarySearchFtsKeysTable(db);
  await db.execute('''
    INSERT OR IGNORE INTO library_search_fts_keys (
      fts_rowid, target_type, target_match_key
    )
    SELECT rowid, target_type, target_match_key
    FROM library_search_fts
  ''');
  final ftsCount =
      sqliteFirstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM library_search_fts'),
      ) ??
      0;
  final keyCount =
      sqliteFirstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM library_search_fts_keys'),
      ) ??
      0;
  if (ftsCount != keyCount) {
    await _rebuildLibrarySearchFts(db);
  }
}

Map<String, Object?> _listeningHistoryRowFromLegacyJson(
  Map<String, Object?> row,
) {
  final workKey = row['work_key'] as String? ?? '';
  final lastPlayedAtMs = (row['last_played_at_ms'] as num?)?.toInt() ?? 0;
  final legacyOrder = (row['legacy_order'] as num?)?.toInt() ?? 0;
  final decoded = _decodeJsonMap(row['track_json']);
  if (decoded == null) {
    return <String, Object?>{
      'work_key': workKey,
      'track_path': '',
      'display_name': '',
      'group_key': '',
      'group_title': '',
      'group_subtitle': '',
      'is_single': 0,
      'is_video': 0,
      'duration_ms': 0,
      'remote_cover_url': null,
      'cover_cache_path': null,
      'manual_cover_path': null,
      'remote_metadata_kind': null,
      'extras_json': null,
      'last_played_at_ms': lastPlayedAtMs,
      'legacy_order': legacyOrder,
    };
  }
  final tags = (decoded['tags'] as List?)?.whereType<String>().toList();
  final remoteMetadata = decoded['remoteMetadata'] is Map
      ? Map<String, dynamic>.from(decoded['remoteMetadata'] as Map)
      : null;
  final lyricsPath = decoded['lyricsPath'] as String?;
  final isFavorite = decoded['isFavorite'] == true;
  final lastPlayedPositionMs =
      (decoded['lastPlayedPositionMs'] as num?)?.toInt() ?? 0;
  final fileSizeBytes = (decoded['fileSizeBytes'] as num?)?.toInt();
  final modifiedAt = decoded['modifiedAt'] as String?;
  final scannedAt = decoded['scannedAt'] as String?;
  final extras = <String, Object?>{
    if (tags != null && tags.isNotEmpty) 'tags': tags,
    if (remoteMetadata != null && remoteMetadata.isNotEmpty)
      'remoteMetadata': remoteMetadata,
    if (lyricsPath != null && lyricsPath.isNotEmpty) 'lyricsPath': lyricsPath,
    if (isFavorite) 'isFavorite': true,
    if (lastPlayedPositionMs > 0) 'lastPlayedPositionMs': lastPlayedPositionMs,
    'fileSizeBytes': ?fileSizeBytes,
    'modifiedAt': ?modifiedAt,
    'scannedAt': ?scannedAt,
  };
  return <String, Object?>{
    'work_key': workKey,
    'track_path': decoded['path'] as String? ?? '',
    'display_name': decoded['displayName'] as String? ?? '',
    'group_key': decoded['groupKey'] as String? ?? '',
    'group_title': decoded['groupTitle'] as String? ?? '',
    'group_subtitle': decoded['groupSubtitle'] as String? ?? '',
    'is_single': decoded['isSingle'] == true ? 1 : 0,
    'is_video': decoded['isVideo'] == true ? 1 : 0,
    'duration_ms': (decoded['durationMs'] as num?)?.toInt() ?? 0,
    'remote_cover_url': decoded['remoteCoverUrl'] as String?,
    'cover_cache_path': decoded['coverCachePath'] as String?,
    'manual_cover_path': decoded['manualCoverPath'] as String?,
    'remote_metadata_kind': decoded['remoteMetadataKind'] as String?,
    'extras_json': extras.isEmpty ? null : jsonEncode(extras),
    'last_played_at_ms': lastPlayedAtMs,
    'legacy_order': legacyOrder,
  };
}
