part of 'app_database.dart';

Future<List<Map<String, dynamic>>> _queryFullTrackRows(
  DatabaseExecutor db, {
  List<String>? paths,
}) {
  final where = paths == null
      ? ''
      : 'WHERE t.path IN (${List.filled(paths.length, '?').join(', ')})';
  return db.rawQuery('''
      SELECT
        t.path,
        t.display_name,
        t.group_key,
        t.group_title,
        t.group_subtitle,
        t.is_single,
        t.is_video,
        t.duration_ms,
        scan.scanned_at_ms,
        scan.file_size_bytes,
        scan.modified_at_ms,
        scan.scan_generation,
        playback.last_played_position_ms,
        playback.last_played_at_ms,
        playback.is_favorite,
        assets.cover_cache_path,
        assets.lyrics_path,
        assets.manual_cover_path,
        assets.remote_cover_url,
        remote.remote_metadata_kind,
        remote.remote_metadata_json
      FROM tracks t
      LEFT JOIN track_scan_info scan ON scan.path = t.path
      LEFT JOIN track_playback_state playback ON playback.path = t.path
      LEFT JOIN track_assets assets ON assets.path = t.path
      LEFT JOIN track_remote_metadata remote ON remote.path = t.path
      $where
    ''', paths);
}

Future<List<Map<String, dynamic>>> _queryStartupTrackRows(
  DatabaseExecutor db, {
  List<String>? paths,
}) {
  final where = paths == null
      ? ''
      : 'WHERE t.path IN (${List.filled(paths.length, '?').join(', ')})';
  return db.rawQuery('''
      SELECT
        t.path,
        t.display_name,
        t.group_key,
        t.group_title,
        t.group_subtitle,
        t.is_single,
        t.is_video,
        t.duration_ms,
        scan.scanned_at_ms,
        scan.file_size_bytes,
        scan.modified_at_ms,
        playback.last_played_position_ms,
        playback.last_played_at_ms,
        playback.is_favorite,
        assets.cover_cache_path,
        assets.lyrics_path,
        assets.manual_cover_path,
        assets.remote_cover_url,
        remote.remote_metadata_kind
      FROM tracks t
      LEFT JOIN track_scan_info scan ON scan.path = t.path
      LEFT JOIN track_playback_state playback ON playback.path = t.path
      LEFT JOIN track_assets assets ON assets.path = t.path
      LEFT JOIN track_remote_metadata remote ON remote.path = t.path
      $where
    ''', paths);
}

Future<Map<String, List<String>>> _loadTrackTags(
  DatabaseExecutor db, {
  Iterable<String>? paths,
}) async {
  final args = paths?.toList(growable: false);
  final where = args == null || args.isEmpty
      ? ''
      : 'WHERE path IN (${List.filled(args.length, '?').join(', ')})';
  final rows = await db.rawQuery(
    'SELECT path, tag FROM track_tags $where ORDER BY sort_order ASC',
    args,
  );
  return _trackTagsByPath(rows);
}

Map<String, List<String>> _trackTagsByPath(List<Map<String, Object?>> rows) {
  final tagsByPath = <String, List<String>>{};
  for (final row in rows) {
    final path = row['path'] as String;
    final tag = row['tag'] as String;
    tagsByPath.putIfAbsent(path, () => <String>[]).add(tag);
  }
  return tagsByPath.map(
    (path, tags) => MapEntry(path, List<String>.unmodifiable(tags)),
  );
}

void _writeTrackToBatch(
  Batch batch,
  MusicTrack track, {
  int? scanGeneration,
  bool writeDeferredDetails = true,
}) {
  batch.insert(
    'tracks',
    _trackCoreRow(track),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  batch.insert(
    'track_scan_info',
    _trackScanRow(track, scanGeneration: scanGeneration),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  final playedAt = track.lastPlayedAt?.millisecondsSinceEpoch;
  final favorite = track.isFavorite ? 1 : 0;
  batch.rawInsert(
    '''
    INSERT OR REPLACE INTO track_playback_state (
      path, last_played_position_ms, last_played_at_ms, is_favorite,
      favorite_updated_at_ms
    ) VALUES (?, ?, ?, ?, COALESCE((
      SELECT CASE WHEN is_favorite = ? THEN favorite_updated_at_ms
        ELSE MAX(?, favorite_updated_at_ms + 1) END
      FROM track_playback_state WHERE path = ?
    ), ?))
  ''',
    [
      track.path,
      track.lastPlayedPosition.inMilliseconds,
      playedAt,
      favorite,
      favorite,
      DateTime.now().millisecondsSinceEpoch,
      track.path,
      track.isFavorite ? max(1, playedAt ?? 0) : 0,
    ],
  );
  batch.insert(
    'track_assets',
    _trackAssetsRow(track),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  if (!writeDeferredDetails) return;
  batch.insert(
    'track_remote_metadata',
    _trackRemoteMetadataRow(track),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  batch.delete('track_tags', where: 'path = ?', whereArgs: [track.path]);
  for (var i = 0; i < track.tags.length; i++) {
    batch.insert('track_tags', {
      'path': track.path,
      'tag': track.tags[i],
      'sort_order': i,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

Map<String, dynamic> _trackCoreRow(MusicTrack t) => {
  'path': t.path,
  'display_name': t.displayName,
  'group_key': t.groupKey,
  'group_title': t.groupTitle,
  'group_subtitle': t.groupSubtitle,
  'is_single': t.isSingle ? 1 : 0,
  'is_video': t.isVideo ? 1 : 0,
  'duration_ms': t.duration.inMilliseconds,
};

Map<String, dynamic> _trackScanRow(MusicTrack t, {int? scanGeneration}) => {
  'path': t.path,
  'scanned_at_ms': t.scannedAt?.millisecondsSinceEpoch,
  'file_size_bytes': t.fileSizeBytes,
  'modified_at_ms': t.modifiedAt?.millisecondsSinceEpoch,
  'scan_generation': scanGeneration ?? 0,
};

Map<String, dynamic> _trackAssetsRow(MusicTrack t) => {
  'path': t.path,
  'cover_cache_path': t.coverCachePath,
  'lyrics_path': t.lyricsPath,
  'manual_cover_path': t.manualCoverPath,
  'remote_cover_url': t.remoteCoverUrl,
};

Map<String, dynamic> _trackRemoteMetadataRow(MusicTrack t) => {
  'path': t.path,
  'remote_metadata_kind': t.remoteMetadataKind,
  'remote_metadata_json': _encodeJsonMap(t.remoteMetadata),
};

MusicTrack _trackSummaryFromRow(Map<String, dynamic> row) => MusicTrack(
  path: row['path'] as String,
  displayName: row['display_name'] as String,
  groupKey: row['group_key'] as String,
  groupTitle: row['group_title'] as String,
  groupSubtitle: row['group_subtitle'] as String,
  isSingle: (row['is_single'] as int) == 1,
  isVideo: (row['is_video'] as int? ?? 0) == 1,
  duration: Duration(milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0),
);

MusicTrack _trackStartupFromRow(Map<String, dynamic> row) => MusicTrack(
  path: row['path'] as String,
  displayName: row['display_name'] as String,
  groupKey: row['group_key'] as String,
  groupTitle: row['group_title'] as String,
  groupSubtitle: row['group_subtitle'] as String,
  isSingle: (row['is_single'] as int) == 1,
  isVideo: (row['is_video'] as int? ?? 0) == 1,
  scannedAt: _dateTimeFromMs(row['scanned_at_ms']),
  fileSizeBytes: (row['file_size_bytes'] as num?)?.toInt(),
  modifiedAt: _dateTimeFromMs(row['modified_at_ms']),
  lastPlayedPosition: Duration(
    milliseconds: (row['last_played_position_ms'] as num?)?.toInt() ?? 0,
  ),
  lastPlayedAt: _dateTimeFromMs(row['last_played_at_ms']),
  isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
  coverCachePath: row['cover_cache_path'] as String?,
  lyricsPath: row['lyrics_path'] as String?,
  manualCoverPath: row['manual_cover_path'] as String?,
  remoteCoverUrl: row['remote_cover_url'] as String?,
  remoteMetadataKind: row['remote_metadata_kind'] as String?,
  duration: Duration(milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0),
);

MusicTrack _trackFromRow(
  Map<String, dynamic> row,
  List<String>? tags, {
  List<String>? remoteMetadataKeys,
}) => MusicTrack(
  path: row['path'] as String,
  displayName: row['display_name'] as String,
  groupKey: row['group_key'] as String,
  groupTitle: row['group_title'] as String,
  groupSubtitle: row['group_subtitle'] as String,
  isSingle: (row['is_single'] as int) == 1,
  isVideo: (row['is_video'] as int? ?? 0) == 1,
  scannedAt: _dateTimeFromMs(row['scanned_at_ms']),
  fileSizeBytes: (row['file_size_bytes'] as num?)?.toInt(),
  modifiedAt: _dateTimeFromMs(row['modified_at_ms']),
  lastPlayedPosition: Duration(
    milliseconds: (row['last_played_position_ms'] as num?)?.toInt() ?? 0,
  ),
  lastPlayedAt: _dateTimeFromMs(row['last_played_at_ms']),
  isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
  tags: tags ?? const <String>[],
  coverCachePath: row['cover_cache_path'] as String?,
  lyricsPath: row['lyrics_path'] as String?,
  manualCoverPath: row['manual_cover_path'] as String?,
  remoteCoverUrl: row['remote_cover_url'] as String?,
  remoteMetadataKind: row['remote_metadata_kind'] as String?,
  remoteMetadata: _decodeJsonMap(
    row['remote_metadata_json'],
    keys: remoteMetadataKeys,
  ),
  duration: Duration(milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0),
);

Map<String, dynamic> _libraryEntryToRow(
  LibraryEntryRecord entry, {
  int? scanGeneration,
}) => {
  'library_path': PathMatcher.normalize(entry.libraryPath),
  'path': PathMatcher.normalize(entry.path),
  'kind': entry.kind,
  'state': entry.state,
  'parent_path': entry.parentPath == null
      ? null
      : PathMatcher.normalize(entry.parentPath!),
  'display_name': entry.displayName,
  'group_key': entry.groupKey,
  'group_title': entry.groupTitle,
  'group_subtitle': entry.groupSubtitle,
  'is_single': entry.isSingle ? 1 : 0,
  'is_video': entry.isVideo ? 1 : 0,
  'scanned_at_ms': entry.scannedAt?.millisecondsSinceEpoch,
  'file_size_bytes': entry.fileSizeBytes,
  'modified_at_ms': entry.modifiedAt?.millisecondsSinceEpoch,
  'scan_generation': scanGeneration ?? 0,
};

LibraryEntryRecord _libraryEntryFromRow(Map<String, dynamic> row) {
  return LibraryEntryRecord(
    libraryPath: row['library_path'] as String,
    path: row['path'] as String,
    kind: row['kind'] as String,
    state: row['state'] as String,
    parentPath: row['parent_path'] as String?,
    displayName: row['display_name'] as String? ?? '',
    groupKey: row['group_key'] as String? ?? '',
    groupTitle: row['group_title'] as String? ?? '',
    groupSubtitle: row['group_subtitle'] as String? ?? '',
    isSingle: (row['is_single'] as int? ?? 0) == 1,
    isVideo: (row['is_video'] as int? ?? 0) == 1,
    scannedAt: _dateTimeFromMs(row['scanned_at_ms']),
    fileSizeBytes: (row['file_size_bytes'] as num?)?.toInt(),
    modifiedAt: _dateTimeFromMs(row['modified_at_ms']),
  );
}

Future<Map<String, List<String>>> _loadAsmrWorkTextValues(
  DatabaseExecutor db, {
  required String table,
  required String idColumn,
  required String valueColumn,
  required List<String> ids,
}) async {
  if (ids.isEmpty) return const <String, List<String>>{};
  final valuesById = <String, List<String>>{};
  final uniqueIds = ids.toSet().toList(growable: false);
  for (final chunk in _stringChunks(uniqueIds)) {
    final placeholders = List.filled(chunk.length, '?').join(', ');
    final rows = await db.rawQuery(
      'SELECT $idColumn, $valueColumn FROM $table '
      'WHERE $idColumn IN ($placeholders) ORDER BY sort_order ASC',
      chunk,
    );
    for (final row in rows) {
      final id = row[idColumn] as String?;
      final value = row[valueColumn] as String?;
      if (id == null || value == null) continue;
      valuesById.putIfAbsent(id, () => <String>[]).add(value);
    }
  }
  return valuesById.map(
    (id, values) => MapEntry(id, List<String>.unmodifiable(values)),
  );
}

Map<String, Object?> _asmrWorkToRow(AsmrWorkRecord work, {bool? isFavorite}) =>
    {
      'work_key': work.workKey,
      'id': work.id,
      'resources_json': work.resourcesJson,
      'title': work.title,
      'circle_name': work.circleName,
      'source_id': work.sourceId,
      'source_type': work.sourceType,
      'source_url': work.sourceUrl,
      'cover_url': work.coverUrl,
      'thumbnail_url': work.thumbnailUrl,
      'main_cover_url': work.mainCoverUrl,
      'release_date_ms': work.releaseDate?.millisecondsSinceEpoch,
      'create_date_ms': work.createDate?.millisecondsSinceEpoch,
      'duration_ms': work.duration.inMilliseconds,
      'dl_count': work.dlCount,
      'review_count': work.reviewCount,
      'rating': work.rating,
      'has_subtitle': work.hasSubtitle ? 1 : 0,
      'is_favorite': (isFavorite ?? work.isFavorite) ? 1 : 0,
      'listen_status': switch (isFavorite) {
        true => 'marked',
        false when work.listenStatus == 'marked' => null,
        _ => work.listenStatus,
      },
      'user_rating': work.userRating,
      'review_text': work.reviewText,
      'review_updated_at_ms': work.reviewUpdatedAt?.millisecondsSinceEpoch,
    };

void _writeAsmrWorkToBatch(
  Batch batch,
  AsmrWorkRecord work, {
  bool? isFavorite,
  Map<String, Object?>? existingRow,
  List<String>? existingVoiceActors,
  List<String>? existingTags,
}) {
  final row = _asmrWorkToRow(work, isFavorite: isFavorite);
  if (!mapEquals(row, existingRow)) {
    batch.insert(
      'asmr_works',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  void replaceTextValues(String table, String column, List<String> values) {
    batch.delete(table, where: 'work_id = ?', whereArgs: [work.workKey]);
    for (final (index, value) in values.indexed) {
      batch.insert(table, {
        'work_id': work.workKey,
        column: value,
        'sort_order': index,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  if (!listEquals(work.voiceActors, existingVoiceActors)) {
    replaceTextValues('asmr_work_voice_actors', 'name', work.voiceActors);
  }
  if (!listEquals(work.tags, existingTags)) {
    replaceTextValues('asmr_work_tags', 'tag', work.tags);
  }
}

void _replaceAsmrWorkListInBatch(
  Batch batch,
  String listType,
  List<AsmrWorkRecord> works,
) {
  for (final work in works) {
    _writeAsmrWorkToBatch(batch, work);
  }
  _replaceAsmrWorkListMembershipInBatch(
    batch,
    listType,
    works.map((work) => work.workKey).toList(growable: false),
  );
}

void _replaceAsmrWorkListMembershipInBatch(
  Batch batch,
  String listType,
  List<String> workIds,
) {
  batch.delete(
    'asmr_work_lists',
    where: 'list_type = ?',
    whereArgs: [listType],
  );
  for (var i = 0; i < workIds.length; i++) {
    batch.insert('asmr_work_lists', {
      'list_type': listType,
      'work_id': workIds[i],
      'sort_order': i,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

void _deleteUnreferencedAsmrWorksInBatch(Batch batch, {List<String>? workIds}) {
  const referencedWorkIds = 'SELECT work_id FROM asmr_work_lists';
  if (workIds == null) {
    batch.delete(
      'asmr_work_voice_actors',
      where: 'work_id NOT IN ($referencedWorkIds)',
    );
    batch.delete(
      'asmr_work_tags',
      where: 'work_id NOT IN ($referencedWorkIds)',
    );
    batch.delete('asmr_works', where: 'work_key NOT IN ($referencedWorkIds)');
    return;
  }
  if (workIds.isEmpty) return;
  for (final chunk in _stringChunks(workIds)) {
    final placeholders = List.filled(chunk.length, '?').join(', ');
    String unreferenced(String column) =>
        '$column IN ($placeholders) AND $column NOT IN ($referencedWorkIds)';
    batch.delete(
      'asmr_work_voice_actors',
      where: unreferenced('work_id'),
      whereArgs: chunk,
    );
    batch.delete(
      'asmr_work_tags',
      where: unreferenced('work_id'),
      whereArgs: chunk,
    );
    batch.delete(
      'asmr_works',
      where: unreferenced('work_key'),
      whereArgs: chunk,
    );
  }
}

void _replaceAsmrSyncOperationsInBatch(
  Batch batch,
  List<AsmrSyncOperationRecord> operations,
  String accountKey,
) {
  batch.delete(
    'asmr_sync_operations',
    where: 'account_key = ?',
    whereArgs: [accountKey],
  );
  for (var i = 0; i < operations.length; i++) {
    _writeAsmrSyncOperationToBatch(batch, operations[i], i, accountKey);
  }
}

void _writeAsmrSyncOperationToBatch(
  Batch batch,
  AsmrSyncOperationRecord operation,
  int sortOrder,
  String accountKey,
) {
  batch.insert(
    'asmr_sync_operations',
    _asmrSyncOperationToRow(operation, sortOrder, accountKey),
  );
}

Map<String, Object?> _asmrSyncOperationToRow(
  AsmrSyncOperationRecord operation,
  int sortOrder,
  String accountKey,
) => {
  'type': operation.type,
  'work_id': operation.workId,
  'source_id': operation.sourceId,
  'created_at_ms': operation.createdAt.millisecondsSinceEpoch,
  'retry_count': operation.retryCount,
  'progress': operation.progress,
  'user_rating': operation.userRating,
  'review_text': operation.reviewText,
  'has_review_payload': operation.hasReviewPayload ? 1 : 0,
  'account_key': accountKey,
  'sort_order': sortOrder,
};

AsmrWorkRecord _asmrWorkFromRow(
  Map<String, dynamic> row, {
  List<String>? voiceActors,
  List<String>? tags,
}) {
  return AsmrWorkRecord(
    id: (row['id'] as num?)?.toInt() ?? 0,
    workKey: row['work_key'] as String?,
    resourcesJson: row['resources_json'] as String?,
    title: row['title'] as String? ?? '',
    circleName: row['circle_name'] as String? ?? '',
    sourceId: row['source_id'] as String? ?? '',
    sourceType: row['source_type'] as String? ?? '',
    sourceUrl: row['source_url'] as String? ?? '',
    coverUrl: row['cover_url'] as String? ?? '',
    thumbnailUrl: row['thumbnail_url'] as String? ?? '',
    mainCoverUrl: row['main_cover_url'] as String? ?? '',
    releaseDate: _dateTimeFromMs(row['release_date_ms']),
    createDate: _dateTimeFromMs(row['create_date_ms']),
    duration: Duration(
      milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0,
    ),
    dlCount: (row['dl_count'] as num?)?.toInt() ?? 0,
    reviewCount: (row['review_count'] as num?)?.toInt() ?? 0,
    rating: (row['rating'] as num?)?.toDouble() ?? 0,
    voiceActors: voiceActors ?? const <String>[],
    tags: tags ?? const <String>[],
    hasSubtitle: (row['has_subtitle'] as int? ?? 0) == 1,
    isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
    listenStatus: row['listen_status'] as String?,
    userRating: (row['user_rating'] as num?)?.toInt(),
    reviewText: row['review_text'] as String? ?? '',
    reviewUpdatedAt: _dateTimeFromMs(row['review_updated_at_ms']),
  );
}

Map<String, dynamic> _sessionCoreRow(
  PlaybackSessionRecord session,
  int sortOrder,
) => {
  'id': session.id,
  'track_path': session.trackPath,
  'is_temporary': session.isTemporary ? 1 : 0,
  'loop_mode': session.loopModeIndex,
  'created_at_ms': session.createdAtMs,
  'updated_at_ms': session.updatedAtMs,
  'last_played_at_ms': session.lastPlayedAtMs,
  'sort_order': sortOrder,
};

Map<String, dynamic> _sessionPlaybackStateRow(PlaybackSessionRecord session) =>
    {
      'session_id': session.id,
      'volume': session.volume,
      'speed': session.speed,
      'position_ms': session.positionMs,
      'duration_ms': session.durationMs,
      'current_queue_index': session.currentQueueIndex,
      'channel_swap': session.channelSwapEnabled ? 1 : 0,
    };

Map<String, dynamic> _sessionAudioEffectsRow(PlaybackSessionRecord session) => {
  'session_id': session.id,
  'skip_silence_enabled': session.audioEffects.skipSilenceEnabled ? 1 : 0,
  'noise_reduction_enabled': session.audioEffects.noiseReductionEnabled ? 1 : 0,
  'volume_normalization_enabled':
      session.audioEffects.volumeNormalizationEnabled ? 1 : 0,
  'eq_enabled': session.audioEffects.eqEnabled ? 1 : 0,
  'eq_preset_id': session.audioEffects.eqPresetId,
  'panning': session.audioEffects.panning,
  'front_back': session.audioEffects.frontBack,
};

void _writeSessionDetailsToBatch(
  Batch batch,
  PlaybackSessionRecord session, {
  bool includeQueue = true,
  bool includeEffects = true,
  bool includeSessionState = true,
  _PlaybackQueueRows? queueRows,
}) {
  if (includeSessionState) {
    batch.insert(
      'session_playback_state',
      _sessionPlaybackStateRow(session),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  if (includeEffects) _writeSessionAudioEffectsToBatch(batch, session);
  if (includeQueue) {
    _writePlaybackQueueToBatch(batch, session, rows: queueRows);
  }
}

void _writeSessionAudioEffectsToBatch(
  Batch batch,
  PlaybackSessionRecord session,
) {
  batch.insert(
    'session_audio_effects',
    _sessionAudioEffectsRow(session),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  batch.delete(
    'session_eq_bands',
    where: 'session_id = ?',
    whereArgs: [session.id],
  );
  for (final entry in session.audioEffects.eqBandLevels.entries) {
    batch.insert('session_eq_bands', {
      'session_id': session.id,
      'frequency_hz': entry.key,
      'gain_db': entry.value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

typedef _PlaybackQueueRows = ({
  Map<String, dynamic>? queue,
  List<Map<String, dynamic>> entries,
  List<Map<String, dynamic>> tracks,
});

_PlaybackQueueRows _playbackQueueDeltaRows(
  (String, PlaybackQueueDeltaRecord) input,
) {
  final (sessionId, delta) = input;
  final custom = delta.customTracks ?? const <MusicTrack>[];
  final header = delta.header;
  return (
    queue: header == null
        ? null
        : {
            'session_id': sessionId,
            'name': header.name,
            'color_value': header.colorValue,
            'entry_count': header.entryCount,
            'track_count': header.trackCount,
          },
    entries: [
      for (final change in delta.upserted)
        {
          'session_id': sessionId,
          'entry_id': change.entry.id,
          'kind': change.entry.kind,
          'title': change.entry.title,
          'work_root_path': change.entry.workRootPath,
          'path_match_key': _queuePathMatchKey(change.entry.workRootPath),
          'sort_order': change.position,
        },
    ],
    tracks: [
      for (final change in delta.upserted)
        if (change.writeTracks)
          for (final (index, track) in change.entry.tracks.indexed)
            _queueTrackRow(
              sessionId: sessionId,
              entryId: change.entry.id,
              track: track,
              duplicateIndex: index,
              sortOrder: index,
            ),
      if (delta.replaceCustomTracks)
        for (final (index, track) in custom.indexed)
          _queueTrackRow(
            sessionId: sessionId,
            entryId: '__custom_queue__',
            track: track,
            duplicateIndex: index,
            sortOrder: index,
          ),
    ],
  );
}

void _writePlaybackQueueDelta(
  Batch batch,
  String sessionId,
  PlaybackQueueDeltaRecord delta,
  _PlaybackQueueRows rows,
) {
  for (final id in delta.deleted) {
    batch.delete(
      'playback_queue_entries',
      where: 'session_id = ? AND entry_id = ?',
      whereArgs: [sessionId, id],
    );
  }
  for (final id in [
    ...delta.deleted,
    for (final change in delta.upserted)
      if (change.writeTracks) change.entry.id,
    if (delta.replaceCustomTracks) '__custom_queue__',
  ]) {
    batch.delete(
      'playback_queue_entry_tracks',
      where: 'session_id = ? AND entry_id = ?',
      whereArgs: [sessionId, id],
    );
  }
  if (rows.queue case final row?) {
    batch.insert(
      'playback_queues',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  for (final row in rows.entries) {
    batch.insert(
      'playback_queue_entries',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  for (final position in delta.moved.entries) {
    batch.update(
      'playback_queue_entries',
      {'sort_order': position.value},
      where: 'session_id = ? AND entry_id = ?',
      whereArgs: [sessionId, position.key],
    );
  }
  for (final row in rows.tracks) {
    batch.insert('playback_queue_entry_tracks', row);
  }
}

void _writePlaybackQueueToBatch(
  Batch batch,
  PlaybackSessionRecord session, {
  _PlaybackQueueRows? rows,
}) {
  batch.delete(
    'playback_queue_entry_tracks',
    where: 'session_id = ?',
    whereArgs: [session.id],
  );
  batch.delete(
    'playback_queue_entries',
    where: 'session_id = ?',
    whereArgs: [session.id],
  );
  batch.delete(
    'playback_queues',
    where: 'session_id = ?',
    whereArgs: [session.id],
  );
  final prepared = rows ?? _playbackQueueRows(session);
  final queue = prepared.queue;
  if (queue != null) {
    batch.insert(
      'playback_queues',
      queue,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  for (final row in prepared.entries) {
    batch.insert(
      'playback_queue_entries',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
  for (final row in prepared.tracks) {
    batch.insert(
      'playback_queue_entry_tracks',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

_PlaybackQueueRows _playbackQueueRows(PlaybackSessionRecord session) {
  final entries = <Map<String, dynamic>>[];
  final tracks = <Map<String, dynamic>>[];
  final queue = session.playbackQueue;
  final customTracks = session.customQueueTracks;
  if (customTracks != null &&
      (queue == null ||
          customTracks.length ==
              queue.entries.fold<int>(
                    0,
                    (count, entry) => count + entry.tracks.length,
                  ) +
                  1)) {
    final storedTracks = queue == null ? customTracks : customTracks.take(1);
    for (final (i, track) in storedTracks.indexed) {
      tracks.add(
        _queueTrackRow(
          sessionId: session.id,
          entryId: '__custom_queue__',
          track: track,
          duplicateIndex: i,
          sortOrder: i,
        ),
      );
    }
  }
  if (queue == null) return (queue: null, entries: entries, tracks: tracks);
  final queueRow = <String, dynamic>{
    'session_id': session.id,
    'name': queue.name,
    'color_value': queue.colorValue,
    'entry_count': queue.entries.length,
    'track_count': queue.entries.fold<int>(
      0,
      (count, entry) => count + entry.tracks.length,
    ),
  };
  for (var entryIndex = 0; entryIndex < queue.entries.length; entryIndex++) {
    final entry = queue.entries[entryIndex];
    entries.add({
      'session_id': session.id,
      'entry_id': entry.id,
      'kind': entry.kind,
      'title': entry.title,
      'work_root_path': entry.workRootPath,
      'path_match_key': _queuePathMatchKey(entry.workRootPath),
      'sort_order': entryIndex,
    });
    for (var trackIndex = 0; trackIndex < entry.tracks.length; trackIndex++) {
      tracks.add(
        _queueTrackRow(
          sessionId: session.id,
          entryId: entry.id,
          track: entry.tracks[trackIndex],
          duplicateIndex: trackIndex,
          sortOrder: trackIndex,
        ),
      );
    }
  }
  return (queue: queueRow, entries: entries, tracks: tracks);
}

Map<String, dynamic> _queueTrackRow({
  required String sessionId,
  required String entryId,
  required MusicTrack track,
  required int duplicateIndex,
  required int sortOrder,
}) => {
  'session_id': sessionId,
  'entry_id': entryId,
  'track_path': track.path,
  'path_match_key': _queuePathMatchKey(track.path),
  'display_name': track.displayName,
  'group_key': track.groupKey,
  'group_title': track.groupTitle,
  'group_subtitle': track.groupSubtitle,
  'is_single': track.isSingle ? 1 : 0,
  'is_video': track.isVideo ? 1 : 0,
  'duration_ms': track.duration.inMilliseconds,
  'file_size_bytes': track.fileSizeBytes,
  'remote_cover_url': track.remoteCoverUrl,
  'remote_metadata_kind': track.remoteMetadataKind,
  'remote_metadata_json': _encodeJsonMap(track.remoteMetadata),
  'duplicate_index': duplicateIndex,
  'sort_order': sortOrder,
};

PlaybackSessionRecord _sessionFromRow(
  Map<String, dynamic> row, {
  required List<MusicTrack>? customQueueTracks,
  required PlaybackQueueRecord? playbackQueue,
  required AudioEffectsRecord audioEffects,
}) => PlaybackSessionRecord(
  id: row['id'] as String,
  trackPath: row['track_path'] as String,
  isTemporary: (row['is_temporary'] as int? ?? 0) == 1,
  loopModeIndex: row['loop_mode'] as int,
  volume: (row['volume'] as num?)?.toDouble() ?? 1.0,
  speed: (row['speed'] as num?)?.toDouble() ?? 1.0,
  positionMs: (row['position_ms'] as num?)?.toInt() ?? 0,
  durationMs: (row['duration_ms'] as num?)?.toInt() ?? 0,
  customQueueTracks: customQueueTracks,
  playbackQueue: playbackQueue,
  currentQueueIndex: (row['current_queue_index'] as num?)?.toInt() ?? 0,
  channelSwapEnabled: (row['channel_swap'] as int? ?? 0) == 1,
  audioEffects: audioEffects,
  createdAtMs: (row['created_at_ms'] as num?)?.toInt(),
  updatedAtMs: (row['updated_at_ms'] as num?)?.toInt(),
  lastPlayedAtMs: (row['last_played_at_ms'] as num?)?.toInt(),
  sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
);

Future<Map<String, Map<int, double>>> _loadSessionEqBandsBySession(
  DatabaseExecutor db,
  List<String> sessionIds,
) async {
  final levelsBySession = <String, Map<int, double>>{};
  for (final ids in _stringChunks(sessionIds)) {
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await db.rawQuery('''
        SELECT session_id, frequency_hz, gain_db
        FROM session_eq_bands
        WHERE session_id IN ($placeholders)
        ORDER BY session_id ASC, frequency_hz ASC
      ''', ids);
    for (final row in rows) {
      final sessionId = row['session_id'] as String?;
      final frequency = (row['frequency_hz'] as num?)?.toInt();
      final gain = (row['gain_db'] as num?)?.toDouble();
      if (sessionId == null || frequency == null || gain == null) continue;
      levelsBySession.putIfAbsent(sessionId, () => <int, double>{})[frequency] =
          gain;
    }
  }
  return levelsBySession;
}

Future<Map<String, List<Map<String, dynamic>>>>
_loadPlaybackQueueEntriesBySession(
  DatabaseExecutor db,
  List<String> sessionIds,
) async {
  final entriesBySession = <String, List<Map<String, dynamic>>>{};
  for (final ids in _stringChunks(sessionIds)) {
    final placeholders = List.filled(ids.length, '?').join(', ');
    final paged = sessionIds.length == 1;
    Map<String, dynamic>? last;
    do {
      final cursor = last;
      final rows = await db.rawQuery('''
        SELECT session_id, entry_id, kind, title, work_root_path, sort_order
        FROM playback_queue_entries
        WHERE session_id IN ($placeholders)
          ${cursor == null ? '' : 'AND (sort_order > ? OR (sort_order = ? AND entry_id > ?))'}
        ORDER BY session_id ASC, sort_order ASC, entry_id ASC
        ${paged ? 'LIMIT 512' : ''}
      ''',
        [
          ...ids,
          if (cursor != null) ...[
            cursor['sort_order'],
            cursor['sort_order'],
            cursor['entry_id'],
          ],
        ],
      );
      for (final row in rows) {
        final sessionId = row['session_id'] as String;
        entriesBySession.putIfAbsent(sessionId, () => []).add(row);
      }
      last = paged && rows.length == 512 ? rows.last : null;
    } while (last != null);
  }
  return entriesBySession;
}

Future<Map<String, List<Map<String, dynamic>>>> _loadQueueTracksByEntry(
  DatabaseExecutor db,
  List<String> sessionIds,
) async {
  final tracksByEntry = <String, List<Map<String, dynamic>>>{};
  for (final ids in _stringChunks(sessionIds)) {
    final placeholders = List.filled(ids.length, '?').join(', ');
    final paged = sessionIds.length == 1;
    Map<String, dynamic>? last;
    do {
      final cursor = last;
      final rows = await db.rawQuery('''
        SELECT
          session_id,
          entry_id,
          track_path,
          display_name,
          group_key,
          group_title,
          group_subtitle,
          is_single,
          is_video,
          duration_ms,
          file_size_bytes,
          remote_cover_url,
          remote_metadata_kind,
          remote_metadata_json,
          duplicate_index,
          sort_order
        FROM playback_queue_entry_tracks
        WHERE session_id IN ($placeholders)
          ${cursor == null ? '' : 'AND (entry_id > ? OR (entry_id = ? AND sort_order > ?))'}
        ORDER BY session_id ASC, entry_id ASC, sort_order ASC
        ${paged ? 'LIMIT 512' : ''}
      ''',
        [
          ...ids,
          if (cursor != null) ...[
            cursor['entry_id'],
            cursor['entry_id'],
            cursor['sort_order'],
          ],
        ],
      );
      for (final row in rows) {
        final sessionId = row['session_id'] as String;
        final entryId = row['entry_id'] as String;
        tracksByEntry.putIfAbsent(_queueEntryKey(sessionId, entryId), () => []).add(row);
      }
      last = paged && rows.length == 512 ? rows.last : null;
    } while (last != null);
  }
  return tracksByEntry;
}

AudioEffectsRecord _sessionAudioEffectsFromRow(
  Map<String, dynamic> row,
  Map<int, double> levels,
) {
  return AudioEffectsRecord(
    skipSilenceEnabled: (row['skip_silence_enabled'] as int? ?? 0) == 1,
    noiseReductionEnabled: (row['noise_reduction_enabled'] as int? ?? 0) == 1,
    volumeNormalizationEnabled:
        (row['volume_normalization_enabled'] as int? ?? 0) == 1,
    eqEnabled: (row['eq_enabled'] as int? ?? 0) == 1,
    eqPresetId: (row['eq_preset_id'] as String?)?.trim().isEmpty ?? true
        ? null
        : row['eq_preset_id'] as String?,
    eqBandLevels: Map<int, double>.unmodifiable(levels),
    panning: (row['panning'] as num?)?.toDouble() ?? 0.0,
    frontBack: (row['front_back'] as num?)?.toDouble() ?? 0.0,
  );
}

List<MusicTrack>? _customQueueTracksForSession(
  String sessionId,
  Map<String, List<Map<String, dynamic>>> queueTracksByEntry,
) {
  final rows =
      queueTracksByEntry[_queueEntryKey(sessionId, '__custom_queue__')];
  if (rows == null) return null;
  if (rows.isEmpty) return null;
  return rows.map(_queueTrackFromRow).toList(growable: false);
}

PlaybackQueueRecord? _playbackQueueForSession(
  String sessionId,
  Map<String, dynamic> sessionRow,
  Map<String, List<Map<String, dynamic>>> queueEntriesBySession,
  Map<String, List<Map<String, dynamic>>> queueTracksByEntry,
) {
  final queueName = sessionRow['queue_name'] as String?;
  if (queueName == null) return null;
  final entryRows =
      queueEntriesBySession[sessionId] ?? const <Map<String, dynamic>>[];
  final entries = <PlaybackQueueEntryRecord>[];
  for (final entryRow in entryRows) {
    final entryId = entryRow['entry_id'] as String;
    final trackRows =
        queueTracksByEntry[_queueEntryKey(sessionId, entryId)] ??
        const <Map<String, dynamic>>[];
    entries.add(_queueEntryFromRows(entryRow, trackRows));
  }
  return PlaybackQueueRecord(
    name: queueName,
    colorValue: (sessionRow['queue_color_value'] as num?)?.toInt(),
    entries: entries,
  );
}

PlaybackQueueEntryRecord _queueEntryFromRows(
  Map<String, dynamic> entryRow,
  List<Map<String, dynamic>> trackRows,
) => PlaybackQueueEntryRecord(
  id: entryRow['entry_id'] as String,
  kind: entryRow['kind'] as String? ?? 'track',
  title: entryRow['title'] as String? ?? '',
  workRootPath: entryRow['work_root_path'] as String?,
  tracks: trackRows.map(_queueTrackFromRow).toList(growable: false),
);

Iterable<List<String>> _stringChunks(List<String> values) sync* {
  for (
    var start = 0;
    start < values.length;
    start += _sqliteInClauseBatchSize
  ) {
    final end = (start + _sqliteInClauseBatchSize).clamp(0, values.length);
    yield values.sublist(start, end);
  }
}

String _queueEntryKey(String sessionId, String entryId) =>
    '$sessionId\n$entryId';

MusicTrack _queueTrackFromRow(Map<String, dynamic> row) => MusicTrack(
  path: row['track_path'] as String,
  displayName: row['display_name'] as String? ?? '',
  groupKey: row['group_key'] as String? ?? '',
  groupTitle: row['group_title'] as String? ?? '',
  groupSubtitle: row['group_subtitle'] as String? ?? '',
  isSingle: (row['is_single'] as int? ?? 0) == 1,
  isVideo: (row['is_video'] as int? ?? 0) == 1,
  duration: Duration(milliseconds: (row['duration_ms'] as num?)?.toInt() ?? 0),
  fileSizeBytes: (row['file_size_bytes'] as num?)?.toInt(),
  remoteCoverUrl: row['remote_cover_url'] as String?,
  remoteMetadataKind: row['remote_metadata_kind'] as String?,
  remoteMetadata: _decodeJsonMap(row['remote_metadata_json']),
);

DateTime? _dateTimeFromMs(Object? value) {
  if (value is num && value > 0) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt());
  }
  return null;
}

String? _encodeJsonMap(Map<String, Object?>? value) {
  if (value == null || value.isEmpty) return null;
  return json.encode(value);
}

Map<String, Object?>? _decodeJsonMap(Object? value, {List<String>? keys}) {
  if (value is! String || value.isEmpty) return null;
  try {
    final raw = json.decode(value);
    if (raw is! Map) return null;
    final metadata = raw.cast<String, Object?>();
    if (keys == null) return metadata;
    return <String, Object?>{
      for (final key in keys)
        if (metadata.containsKey(key)) key: metadata[key],
    };
  } catch (_) {
    return null;
  }
}

List<MusicTrack> _startupTracksFromRows(List<Map<String, Object?>> rows) {
  return rows.map(_trackStartupFromRow).toList(growable: false);
}

List<MusicTrack> _recommendationTracksFromRows(
  (List<Map<String, Object?>>, List<Map<String, Object?>>) rows,
) {
  final tagsByPath = _trackTagsByPath(rows.$2);
  return rows.$1
      .map(
        (row) => _trackFromRow(
          row,
          tagsByPath[row['path'] as String],
          remoteMetadataKeys: const [
            'id',
            'circleName',
            'circle',
            'tags',
            'voiceActors',
            'vas',
            'sourceId',
          ],
        ),
      )
      .toList(growable: false);
}
