part of 'app_database.dart';

extension AppDatabaseAudioDetails on AppDatabase {
  Future<AudioDetailRecord?> loadAudioDetailRecord({
    required String targetType,
    required String targetPath,
  }) async {
    return _runDatabaseReadSync((db) {
      final records = _loadAudioDetailRecordsSync(db, <(String, String)>[
        (targetType, PathMatcher.normalize(targetPath)),
      ]);
      return records.isEmpty ? null : records.first;
    });
  }

  Future<List<AudioDetailRecord>> loadAudioDetailRecords(
    Iterable<(String, String)> targets,
  ) => _loadNormalizedAudioDetailRecords(targets);

  /// Queries only `duration_ms` for the requested `(targetType, targetPath)`
  /// pairs without hydrating child tables or unused columns. Keys in the
  /// returned map use `'${targetType}\x1F${normalizedTargetPath}'`.
  Future<Map<String, int>> loadAudioDetailDurations(
    Iterable<(String, String)> targets,
  ) async {
    final pathsByType = _groupTargetsByType(targets, normalize: true);
    if (pathsByType.isEmpty) return const <String, int>{};
    return _runDatabaseReadSync((db) {
      final result = <String, int>{};
      for (final entry in pathsByType.entries) {
        final rows = _queryWhereInSync(
          db,
          'audio_details',
          'target_path',
          entry.value,
          columns: const ['target_path', 'duration_ms'],
          extraWhere: 'target_type = ?',
          prefixArgs: [entry.key],
        );
        for (final row in rows) {
          result[_audioDetailTargetKey(entry.key, row['target_path']!)] =
              (row['duration_ms'] as num?)?.toInt() ?? 0;
        }
      }
      return result;
    });
  }

  /// Lightweight projection query for library search & category snapshots.
  /// Selects only columns used by search, filtering, and sorting.
  Future<List<AudioDetailRecord>> loadAudioDetailSearchRecords(
    Iterable<(String, String)> targets,
  ) => _loadNormalizedAudioDetailRecords(
    targets,
    parentColumns: const <String>[
      'target_type',
      'target_path',
      'rj_code',
      'work_title',
      'circle_name',
      'release_date_ms',
      'duration_ms',
      'rating',
      'listen_status',
      'user_rating',
      'review_text',
      'review_updated_at_ms',
    ],
  );

  Future<List<AudioDetailRecord>> _loadNormalizedAudioDetailRecords(
    Iterable<(String, String)> targets, {
    List<String>? parentColumns,
  }) async {
    final targetList = targets.toList(growable: false);
    if (targetList.isEmpty) return const <AudioDetailRecord>[];
    return _runDatabaseReadSync((db) {
      final normalized = [
        for (final target in targetList)
          (target.$1, PathMatcher.normalize(target.$2)),
      ];
      return _loadAudioDetailRecordsSync(
        db,
        normalized,
        parentColumns: parentColumns,
      );
    });
  }

  Future<List<AudioDetailRecord>> loadAudioDetailsByListenStatus(
    String listenStatus,
  ) {
    final normalized = listenStatus.trim();
    if (normalized.isEmpty) return Future.value(const <AudioDetailRecord>[]);
    return _runDatabaseReadSync((db) {
      final parentRows = db.select(
        'SELECT * FROM audio_details WHERE listen_status = ?',
        [normalized],
      );
      if (parentRows.isEmpty) return const <AudioDetailRecord>[];
      return _hydrateAudioDetailParentRowsSync(db, parentRows);
    });
  }

  Future<void> upsertAudioDetailRecord(AudioDetailRecord detail) =>
      upsertAudioDetailRecords([detail]);

  Future<void> upsertAudioDetailRecords(Iterable<AudioDetailRecord> details) {
    final values = details.toList(growable: false);
    if (values.isEmpty) return Future.value();
    return _runDatabaseWrite(
      (db) => db.transaction((txn) => _saveDetails(txn, values)),
    );
  }

  Future<void> _saveDetails(Transaction txn, Iterable<AudioDetailRecord> details) async {
    final byTarget = {
      for (final detail in details)
        (detail.targetType, PathMatcher.normalize(detail.targetPath)): detail,
    };
    if (byTarget.isEmpty) return;
    final previous = {
      for (final row in await _queryWhereIn(
        txn, 'audio_details', 'target_path', byTarget.keys.map((key) => key.$2).toSet(),
        columns: const ['target_type', 'target_path', 'rj_code'],
      ))
        (row['target_type'], row['target_path']): row['rj_code'],
    };
    final batch = txn.batch();
    for (final detail in byTarget.values) {
      _writeAudioDetailRecordToBatch(batch, detail);
    }
    await batch.commit(noResult: true);
    await _refreshLibrarySearchFtsForTargets(txn, byTarget.keys);
    final paths = <String>{};
    for (final target in byTarget.keys) {
      if ((previous[target] ?? '') == byTarget[target]!.rjCode) continue;
      final rows = await _queryTimeSegmentLabelRowsForTarget(
        txn, target.$2, isFolder: target.$1 == 'libraryRootFolder',
        columns: const ['track_key'],
      );
      paths.addAll(rows.map((row) => row['track_key'] as String));
    }
    if (paths.isEmpty) return;
    final identities = await _loadTimeSegmentPortableKeys(txn, paths);
    final updates = txn.batch();
    for (final path in paths) {
      updates.update('time_segment_labels',
        _timeSegmentPortableKeyFields(identities[path]),
        where: 'track_match_key = ? AND track_key = ?',
        whereArgs: [PathMatcher.equivalenceKey(path), path],
      );
    }
    await updates.commit(noResult: true);
    _hasPortableTimeSegmentLabels = null;
  }

  Future<void> deleteAudioDetailRecord({
    required String targetType,
    required String targetPath,
  }) => deleteAudioDetailRecords([(targetType, targetPath)]);

  Future<void> deleteAudioDetailRecords(
    Iterable<(String, String)> targets,
  ) async {
    final pathsByType = _groupTargetsByType(targets, normalize: true);
    if (pathsByType.isEmpty) return;
    await _runDatabaseWrite((db) async {
      await db.transaction((transaction) async {
        final batch = transaction.batch();
        for (final entry in pathsByType.entries) {
          for (final chunk in _stringChunks(entry.value)) {
            final where =
                'target_type = ? AND target_path IN (${_sqlPlaceholders(chunk.length)})';
            final args = <Object?>[entry.key, ...chunk];
            for (final table in const [
              'audio_detail_voice_actors',
              'audio_detail_tags',
              'audio_details',
            ]) {
              batch.delete(table, where: where, whereArgs: args);
            }
          }
        }
        await batch.commit(noResult: true);
        await _refreshLibrarySearchFtsForTargets(transaction, targets);
      });
    });
  }

  Future<List<TimeSegmentLabelRecord>> loadTimeSegmentLabelsForTarget(
    String targetPath, {
    required bool isFolder,
  }) => _runDatabaseRead((db) async {
    final rows = await _queryTimeSegmentLabelRowsForTarget(
      db,
      targetPath,
      isFolder: isFolder,
      orderBy: 'start_ms ASC, created_at_ms ASC',
    );
    return rows.map(TimeSegmentLabelRecord.fromRow).toList(growable: false);
  });

  Future<void> importAudioDetails(
    Iterable<AudioDetailRecord> details,
    Iterable<TimeSegmentLabelRecord> labels,
  ) => _runDatabaseWrite(
    (db) => db.transaction((transaction) async {
      await _saveDetails(transaction, details);
      final labelList = [
        for (final label in labels)
          (
            label: label,
            suffix:
                '@${base64Url.encode(utf8.encode(PathMatcher.equivalenceKey(label.trackKey)))}',
          ),
      ];
      if (labelList.isEmpty) return;
      final portableKeys = await _loadTimeSegmentPortableKeys(
        transaction,
        labelList.map((item) => item.label.trackKey),
      );
      final existingById = <String, ({String trackKey, int updatedAtMs})?>{};
      final deletedAtById = <String, int>{};
      Future<void> loadConflicts(Iterable<String> batchIds) async {
        for (final row in await _queryWhereIn(
          transaction,
          'sync_deleted_time_segments',
          'id',
          batchIds,
          columns: const ['id', 'deleted_at_ms'],
        )) {
          deletedAtById[row['id'] as String] =
              (row['deleted_at_ms'] as num).toInt();
        }
        for (final id in batchIds) {
          existingById[id] = null;
        }
        for (final row in await _queryWhereIn(
          transaction,
          'time_segment_labels',
          'id',
          batchIds,
          columns: const ['id', 'track_key', 'updated_at_ms'],
        )) {
          existingById[row['id'] as String] = (
            trackKey: row['track_key'] as String,
            updatedAtMs: (row['updated_at_ms'] as num).toInt(),
          );
        }
      }

      await loadConflicts({
        for (final item in labelList) ...[
          item.label.id,
          '${item.label.id}${item.suffix}',
        ],
      });
      final labelBatch = transaction.batch();
      var hasLabelWrites = false;
      for (final (:label, :suffix) in labelList) {
        var id = label.id;
        var existing = existingById[id];
        // A copied work keeps its remapped ID even after the original label
        // has been deleted from the source work.
        if (existing == null) {
          final mappedId = '$id$suffix';
          final mappedExisting = existingById[mappedId];
          if (mappedExisting != null || deletedAtById.containsKey(mappedId)) {
            id = mappedId;
            existing = mappedExisting;
          }
        }
        while (existing != null &&
            !PathMatcher.equalsNormalized(existing.trackKey, label.trackKey)) {
          id += suffix;
          // Imported IDs may themselves contain an earlier collision suffix.
          if (!existingById.containsKey(id)) await loadConflicts([id]);
          existing = existingById[id];
        }
        final deletedAt = deletedAtById[id];
        if (deletedAt != null && deletedAt >= label.updatedAtMs) continue;
        if (existing != null && existing.updatedAtMs >= label.updatedAtMs) {
          continue;
        }
        if (deletedAt != null) {
          labelBatch.delete(
            'sync_deleted_time_segments',
            where: 'id = ?',
            whereArgs: [id],
          );
          deletedAtById.remove(id);
        }
        existingById[id] = (
          trackKey: label.trackKey,
          updatedAtMs: label.updatedAtMs,
        );
        labelBatch.insert('time_segment_labels', {
          ..._timeSegmentLabelRow(label, portableKeys[label.trackKey]),
          'id': id,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        hasLabelWrites = true;
      }
      if (hasLabelWrites) {
        await labelBatch.commit(noResult: true);
        _hasPortableTimeSegmentLabels = null;
      }
    }),
  );

  // ---- Time segment labels ----

  Future<List<TimeSegmentLabelRecord>> loadTimeSegmentLabels(
    String trackKey,
  ) => _runDatabaseRead((db) async {
    final directRows = await _queryTimeSegmentLabelRowsForTarget(
      db,
      trackKey,
      isFolder: false,
      orderBy: 'start_ms ASC, created_at_ms ASC',
    );
    final byId = <String, TimeSegmentLabelRecord>{};
    for (final row in directRows) {
      final record = TimeSegmentLabelRecord.fromRow({
        ...row,
        'track_key': trackKey,
      });
      byId[record.id] = record;
    }

    var hasPortable = _hasPortableTimeSegmentLabels;
    if (hasPortable == null) {
      final probe = await db.rawQuery(
        'SELECT 1 FROM time_segment_labels '
        'WHERE portable_track_key IS NOT NULL LIMIT 1',
      );
      hasPortable = probe.isNotEmpty;
      _hasPortableTimeSegmentLabels = hasPortable;
    }

    if (hasPortable) {
      final identity = (await _loadTimeSegmentPortableKeys(db, [
        trackKey,
      ]))[trackKey];
      if (identity != null) {
        final List<Map<String, Object?>> rows;
        if (byId.isEmpty) {
          final combined = await db.query(
            'time_segment_labels',
            where: 'portable_track_key = ? OR portable_stem_key = ?',
            whereArgs: [identity.syncKey, identity.stemSyncKey],
          );
          final exact = <Map<String, Object?>>[];
          final alternatives = <Map<String, Object?>>[];
          for (final row in combined) {
            if (row['portable_track_key'] == identity.syncKey) {
              exact.add(row);
            } else {
              alternatives.add(row);
            }
          }
          if (exact.isNotEmpty) {
            rows = exact;
          } else if (alternatives.isNotEmpty &&
              alternatives
                      .map((row) => row['portable_track_key'])
                      .toSet()
                      .length ==
                  1) {
            rows = alternatives;
          } else {
            rows = const <Map<String, Object?>>[];
          }
        } else {
          rows = await db.query(
            'time_segment_labels',
            where: 'portable_track_key = ?',
            whereArgs: [identity.syncKey],
          );
        }
        for (final row in rows) {
          final record = TimeSegmentLabelRecord.fromRow({
            ...row,
            'track_key': trackKey,
          });
          final current = byId[record.id];
          if (current == null || record.updatedAtMs > current.updatedAtMs) {
            byId[record.id] = record;
          }
        }
      }
    }

    final merged = byId.values.toList(growable: false)
      ..sort((a, b) {
        final c = a.startMs.compareTo(b.startMs);
        return c != 0 ? c : a.createdAtMs.compareTo(b.createdAtMs);
      });
    return merged;
  });

  Future<void> upsertTimeSegmentLabel(TimeSegmentLabelRecord label) async {
    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        final identity = (await _loadTimeSegmentPortableKeys(txn, [
          label.trackKey,
        ]))[label.trackKey];
        await txn.insert(
          'time_segment_labels',
          _timeSegmentLabelRow(label, identity),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.delete(
          'sync_deleted_time_segments',
          where: 'id = ?',
          whereArgs: [label.id],
        );
        if (identity != null) {
          _hasPortableTimeSegmentLabels = true;
        }
      }),
    );
  }

  Future<void> deleteTimeSegmentLabel(String id) async {
    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        await txn.delete(
          'time_segment_labels',
          where: 'id = ?',
          whereArgs: [id],
        );
        await txn.insert(
          'sync_deleted_time_segments',
          <String, Object?>{
            'id': id,
            'deleted_at_ms': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        _hasPortableTimeSegmentLabels = null;
      }),
    );
  }

  Future<void> retargetTimeSegmentLabels({
    required String oldTrackKey,
    required String newTrackKey,
  }) async {
    if (oldTrackKey == newTrackKey) return;
    final changed = await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        final rows = await _queryTimeSegmentLabelRowsForTarget(
          txn,
          oldTrackKey,
          isFolder: false,
          columns: const ['id', 'track_key'],
        );
        final batch = txn.batch();
        final newMatchKey = PathMatcher.equivalenceKey(newTrackKey);
        final changed = await _retargetCollectionBindings(txn, oldTrackKey, newTrackKey, isFolder: false);
        if (rows.isEmpty) return changed;
        final identity = (await _loadTimeSegmentPortableKeys(txn, [
          newTrackKey,
        ]))[newTrackKey];
        var hasUpdates = false;
        for (final row in rows) {
          final id = row['id'] as String;
          final trackKey = row['track_key'] as String;
          if (trackKey == newTrackKey) continue;
          batch.update(
            'time_segment_labels',
            {
              'track_key': newTrackKey,
              'track_match_key': newMatchKey,
              ..._timeSegmentPortableKeyFields(identity),
            },
            where: 'id = ?',
            whereArgs: [id],
          );
          hasUpdates = true;
        }
        if (hasUpdates) {
          await batch.commit(noResult: true);
          _hasPortableTimeSegmentLabels = null;
        }
        return changed;
      }),
    );
    if (changed) _collectionChanges.add(null);
  }

  Future<void> retargetTimeSegmentLabelsWithinPath({
    required String oldRoot,
    required String newRoot,
  }) async {
    if (oldRoot == newRoot) return;
    final changed = await _runDatabaseWrite(
    (db) => db.transaction((txn) async {
      final rows = await _queryTimeSegmentLabelRowsForTarget(
        txn,
        oldRoot,
        isFolder: true,
        columns: const ['id', 'track_key'],
      );
      final batch = txn.batch();
      final paths = <String, String>{
        for (final row in rows)
          row['id']! as String: PathMatcher.replaceWithinOrEqual(
            row['track_key']! as String,
            oldRoot,
            newRoot,
          ),
      };
      final portable = await _loadTimeSegmentPortableKeys(txn, paths.values);
      for (final MapEntry(key: id, value: nextTrackKey) in paths.entries) {
        batch.update(
          'time_segment_labels',
          {
            'track_key': nextTrackKey,
            'track_match_key': PathMatcher.equivalenceKey(nextTrackKey),
            ..._timeSegmentPortableKeyFields(portable[nextTrackKey]),
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      await batch.commit(noResult: true);
      if (paths.isNotEmpty) {
        _hasPortableTimeSegmentLabels = null;
      }
      return _retargetCollectionBindings(txn, oldRoot, newRoot, isFolder: true);
    }),
  );
    if (changed) _collectionChanges.add(null);
  }
}

Future<Iterable<Map<String, Object?>>> _queryTimeSegmentLabelRowsForTarget(
  DatabaseExecutor db,
  String targetPath, {
  required bool isFolder,
  List<String>? columns,
  String? orderBy,
}) async {
  final key = PathMatcher.equivalenceKey(targetPath);
  final bounds = isFolder ? _descendantMatchKeyBounds(key) : null;
  final rows = await db.query(
    'time_segment_labels',
    columns: columns,
    where: bounds != null
        ? 'track_match_key = ? OR (track_match_key >= ? AND track_match_key < ?)'
        : 'track_match_key = ?',
    whereArgs: [
      key,
      if (bounds != null) ...[bounds.$1, bounds.$2],
    ],
    orderBy: orderBy,
  );
  return rows.where(
    (row) => isFolder
        ? PathMatcher.isWithinOrEqual(row['track_key'] as String, targetPath)
        : PathMatcher.equalsNormalized(row['track_key'] as String, targetPath),
  );
}

(String, String)? _descendantMatchKeyBounds(String key) {
  if (key.startsWith('remote:')) return null;
  // Binary prefix bounds keep '%' literal. SAF volume roots join the child
  // immediately after ':'.
  final volumeRoot = key.startsWith('content:') && key.endsWith(':');
  final prefix = key.endsWith('/') || volumeRoot ? key : '$key/';
  return (
    prefix,
    '${prefix.substring(0, prefix.length - 1)}${volumeRoot ? ';' : '0'}',
  );
}

Map<String, Object?> _timeSegmentLabelRow(
  TimeSegmentLabelRecord label,
  CrossPlatformTrackIdentity? identity,
) => {
  ...label.toRow(),
  'track_match_key': PathMatcher.equivalenceKey(label.trackKey),
  ..._timeSegmentPortableKeyFields(identity),
};

Map<String, Object?> _timeSegmentPortableKeyFields(
  CrossPlatformTrackIdentity? identity,
) => {
  'portable_track_key': identity?.syncKey,
  'portable_stem_key': identity?.stemSyncKey,
};

Future<Map<String, CrossPlatformTrackIdentity>> _loadTimeSegmentPortableKeys(
  DatabaseExecutor db,
  Iterable<String> paths,
) async {
  final trackKeys = paths.toSet();
  final storedPaths = <String>{};
  for (final key in trackKeys) {
    if (key.startsWith('asmr.one:') ||
        key.contains('::') &&
            !PathMatcher.isContentUri(key) &&
            !PathMatcher.isRemoteUri(key)) {
      continue;
    }
    final normalized = PathMatcher.normalize(key);
    storedPaths.addAll([key, normalized]);
    if (PathMatcher.equivalenceKey(normalized).startsWith('windows:')) {
      storedPaths.add(normalized.replaceAll('\\', '/'));
    }
  }
  final byPath = <String, CrossPlatformTrackIdentity>{};
  for (final chunk in _stringChunks(storedPaths.toList(growable: false))) {
    final index = await _loadLocalTrackIdentityIndex(db, null, paths: chunk);
    byPath.addAll(index.byNormalizedPath);
  }
  return {
    for (final key in trackKeys)
      key: ?(byPath[PathMatcher.equivalenceKey(key)] ??
          _resolveIdentityForLabelTrackKey(key)),
  };
}

const List<(String, String)> _audioDetailChildTables = <(String, String)>[
  ('audio_detail_voice_actors', 'voice_actor'),
  ('audio_detail_tags', 'tag'),
];

String _audioDetailTargetKey(Object targetType, Object targetPath) =>
    '$targetType\x1F$targetPath';

Map<String, Set<String>> _groupTargetsByType(
  Iterable<(String, String)> targets, {
  bool normalize = false,
}) {
  final pathsByType = <String, Set<String>>{};
  for (final (type, targetPath) in targets) {
    pathsByType
        .putIfAbsent(type, () => <String>{})
        .add(normalize ? PathMatcher.normalize(targetPath) : targetPath);
  }
  return pathsByType;
}

Map<String, List<String>> _groupAudioDetailParentPathsByType(
  List<Map<String, Object?>> parentRows,
) {
  final matchedPathsByType = <String, List<String>>{};
  for (final row in parentRows) {
    matchedPathsByType
        .putIfAbsent(row['target_type'] as String, () => <String>[])
        .add(row['target_path'] as String);
  }
  return matchedPathsByType;
}

void _collectAudioDetailChildRows(
  Map<String, List<String>> byTarget,
  String targetType,
  String valueColumn,
  Iterable<Map<String, Object?>> rows,
) {
  for (final row in rows) {
    final key = _audioDetailTargetKey(targetType, row['target_path']!);
    byTarget
        .putIfAbsent(key, () => <String>[])
        .add(row[valueColumn]! as String);
  }
}

List<AudioDetailRecord> _loadAudioDetailRecordsSync(
  SyncSqliteDatabase db,
  Iterable<(String, String)> targets, {
  List<String>? parentColumns,
}) {
  final pathsByType = _groupTargetsByType(targets);
  if (pathsByType.isEmpty) return const <AudioDetailRecord>[];
  final parentRows = <Map<String, Object?>>[
    for (final entry in pathsByType.entries)
      ..._queryWhereInSync(
        db,
        'audio_details',
        'target_path',
        entry.value,
        columns: parentColumns,
        extraWhere: 'target_type = ?',
        prefixArgs: [entry.key],
      ),
  ];
  if (parentRows.isEmpty) return const <AudioDetailRecord>[];
  return _hydrateAudioDetailParentRowsSync(db, parentRows);
}

List<AudioDetailRecord> _hydrateAudioDetailParentRowsSync(
  SyncSqliteDatabase db,
  List<Map<String, Object?>> parentRows,
) {
  final matchedPathsByType = _groupAudioDetailParentPathsByType(parentRows);
  final valuesByTable = <String, Map<String, List<String>>>{};
  for (final (table, valueColumn) in _audioDetailChildTables) {
    final byTarget = <String, List<String>>{};
    for (final entry in matchedPathsByType.entries) {
      _collectAudioDetailChildRows(
        byTarget,
        entry.key,
        valueColumn,
        _queryWhereInSync(
          db,
          table,
          'target_path',
          entry.value,
          columns: ['target_path', valueColumn],
          extraWhere: 'target_type = ?',
          prefixArgs: [entry.key],
          orderBy: 'target_path, sort_order',
        ),
      );
    }
    valuesByTable[table] = byTarget;
  }
  return _audioDetailRecordsFromRows(parentRows, valuesByTable);
}

Future<List<AudioDetailRecord>> _loadAudioDetailRecords(
  DatabaseExecutor db,
  Iterable<(String, String)> targets, {
  List<String>? parentColumns,
}) async {
  final pathsByType = _groupTargetsByType(targets);
  if (pathsByType.isEmpty) return const <AudioDetailRecord>[];
  final parentRows = <Map<String, Object?>>[];
  for (final entry in pathsByType.entries) {
    parentRows.addAll(
      await _queryWhereIn(
        db,
        'audio_details',
        'target_path',
        entry.value,
        columns: parentColumns,
        extraWhere: 'target_type = ?',
        prefixArgs: [entry.key],
      ),
    );
  }
  if (parentRows.isEmpty) return const <AudioDetailRecord>[];
  return _hydrateAudioDetailParentRows(db, parentRows);
}

Future<List<AudioDetailRecord>> _hydrateAudioDetailParentRows(
  DatabaseExecutor db,
  List<Map<String, Object?>> parentRows,
) async {
  final matchedPathsByType = _groupAudioDetailParentPathsByType(parentRows);
  final valuesByTable = <String, Map<String, List<String>>>{};
  for (final (table, valueColumn) in _audioDetailChildTables) {
    final byTarget = <String, List<String>>{};
    for (final entry in matchedPathsByType.entries) {
      _collectAudioDetailChildRows(
        byTarget,
        entry.key,
        valueColumn,
        await _queryWhereIn(
          db,
          table,
          'target_path',
          entry.value,
          columns: ['target_path', valueColumn],
          extraWhere: 'target_type = ?',
          prefixArgs: [entry.key],
          orderBy: 'target_path, sort_order',
        ),
      );
    }
    valuesByTable[table] = byTarget;
  }
  return _audioDetailRecordsFromRows(parentRows, valuesByTable);
}

List<AudioDetailRecord> _audioDetailRecordsFromRows(
  List<Map<String, Object?>> parentRows,
  Map<String, Map<String, List<String>>> valuesByTable,
) {
  return parentRows
      .map((row) {
        final targetType = row['target_type']! as String;
        final targetPath = row['target_path']! as String;
        final key = _audioDetailTargetKey(targetType, targetPath);
        final durationMs = (row['duration_ms'] as num?)?.toInt() ?? 0;
        return AudioDetailRecord(
          targetType: targetType,
          targetPath: targetPath,
          rjCode: row['rj_code'] as String? ?? '',
          workTitle: row['work_title'] as String? ?? '',
          circleName: row['circle_name'] as String? ?? '',
          voiceActors:
              valuesByTable['audio_detail_voice_actors']?[key] ??
              const <String>[],
          tags: valuesByTable['audio_detail_tags']?[key] ?? const <String>[],
          cardCoverPath: row['card_cover_path'] as String?,
          cardCoverSelected: (row['card_cover_selected'] as num?)?.toInt() == 1,
          releaseDate: _dateTimeFromMs(row['release_date_ms']),
          duration: durationMs <= 0 ? null : Duration(milliseconds: durationMs),
          salesCount: (row['sales_count'] as num?)?.toInt(),
          rating: (row['rating'] as num?)?.toDouble(),
          listenStatus: row['listen_status'] as String?,
          userRating: (row['user_rating'] as num?)?.toInt(),
          reviewText: row['review_text'] as String? ?? '',
          reviewUpdatedAt: _dateTimeFromMs(row['review_updated_at_ms']),
          createdAt: _dateTimeFromMs(row['created_at_ms']),
          updatedAt: _dateTimeFromMs(row['updated_at_ms']),
        );
      })
      .toList(growable: false);
}

void _writeAudioDetailRecordToBatch(Batch batch, AudioDetailRecord detail) {
  final targetPath = PathMatcher.normalize(detail.targetPath);
  final values = <String, Object?>{
    'rj_code': detail.rjCode,
    'work_title': detail.workTitle,
    'circle_name': detail.circleName,
    'card_cover_path': detail.cardCoverPath,
    'card_cover_selected': detail.cardCoverSelected ? 1 : 0,
    'release_date_ms': detail.releaseDate?.millisecondsSinceEpoch ?? 0,
    'duration_ms': detail.duration?.inMilliseconds ?? 0,
    'sales_count': detail.salesCount,
    'rating': detail.rating,
    'listen_status': detail.listenStatus,
    'user_rating': detail.userRating,
    'review_text': detail.reviewText,
    'review_updated_at_ms': detail.reviewUpdatedAt?.millisecondsSinceEpoch ?? 0,
    'created_at_ms': detail.createdAt?.millisecondsSinceEpoch ?? 0,
    'updated_at_ms': detail.updatedAt?.millisecondsSinceEpoch ?? 0,
  };
  // INSERT OR IGNORE + UPDATE avoids deleting and re-inserting the row on
  // conflict, preserving AUTOINCREMENT IDs and avoiding secondary index churn.
  batch.insert('audio_details', <String, Object?>{
    'target_type': detail.targetType,
    'target_path': targetPath,
    ...values,
  }, conflictAlgorithm: ConflictAlgorithm.ignore);
  batch.update(
    'audio_details',
    values,
    where: 'target_type = ? AND target_path = ?',
    whereArgs: <Object?>[detail.targetType, targetPath],
  );
  for (final table in <String>[
    'audio_detail_voice_actors',
    'audio_detail_tags',
  ]) {
    batch.delete(
      table,
      where: 'target_type = ? AND target_path = ?',
      whereArgs: <Object?>[detail.targetType, targetPath],
    );
  }
  for (var index = 0; index < detail.voiceActors.length; index++) {
    batch.insert('audio_detail_voice_actors', <String, Object?>{
      'target_type': detail.targetType,
      'target_path': targetPath,
      'voice_actor': detail.voiceActors[index],
      'sort_order': index,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }
  for (var index = 0; index < detail.tags.length; index++) {
    batch.insert('audio_detail_tags', <String, Object?>{
      'target_type': detail.targetType,
      'target_path': targetPath,
      'tag': detail.tags[index],
      'sort_order': index,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }
}
