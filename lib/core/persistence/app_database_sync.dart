part of 'app_database.dart';

const String _crossPlatformSyncDeviceIdKey = 'cross_platform_sync_device_id_v1';

class PersistedSyncTrackRow {
  const PersistedSyncTrackRow({
    required this.syncKey,
    required this.workKey,
    required this.relativePath,
    required this.stemKey,
    required this.positionMs,
    this.lastPlayedAtMs,
    this.progressUpdatedAtMs,
    required this.isFavorite,
    required this.favoriteUpdatedAtMs,
    required this.updatedAtMs,
  });

  final String syncKey;
  final String workKey;
  final String relativePath;
  final String stemKey;
  final int positionMs;
  final int? lastPlayedAtMs;
  final int? progressUpdatedAtMs;
  int get progressVersion => progressUpdatedAtMs ?? lastPlayedAtMs ?? 0;
  final bool isFavorite;
  final int favoriteUpdatedAtMs;
  final int updatedAtMs;
}

class PersistedSyncTimeSegmentRow {
  const PersistedSyncTimeSegmentRow({
    required this.id,
    required this.workKey,
    required this.relativePath,
    required this.name,
    required this.startMs,
    required this.endMs,
    required this.colorValue,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  final String id;
  final String workKey;
  final String relativePath;
  final String name;
  final int startMs;
  final int endMs;
  final int colorValue;
  final int createdAtMs;
  final int updatedAtMs;
}

class PersistedSyncHistoryRow {
  const PersistedSyncHistoryRow({
    required this.workKey,
    required this.title,
    required this.subtitle,
    this.remoteCoverUrl,
    required this.lastPlayedAtMs,
    this.updatedAtMs,
  });

  final String workKey;
  final String title;
  final String subtitle;
  final String? remoteCoverUrl;
  final int lastPlayedAtMs;
  final int? updatedAtMs;
}

class PersistedSyncWorkRow {
  const PersistedSyncWorkRow({
    required this.workKey,
    required this.rjCode,
    this.workTitle = '',
    this.circleName = '',
    this.voiceActors = const <String>[],
    this.tags = const <String>[],
    this.releaseDateMs,
    this.salesCount,
    this.rating,
    this.detailUpdatedAtMs = 0,
    this.listenStatus,
    this.userRating,
    this.reviewText = '',
    this.reviewUpdatedAtMs = 0,
  });

  final String workKey;
  final String rjCode;
  final String workTitle;
  final String circleName;
  final List<String> voiceActors;
  final List<String> tags;
  final int? releaseDateMs;
  final int? salesCount;
  final double? rating;
  final int detailUpdatedAtMs;
  final String? listenStatus;
  final int? userRating;
  final String reviewText;
  final int reviewUpdatedAtMs;
}

class PersistedCrossPlatformSyncSnapshot {
  const PersistedCrossPlatformSyncSnapshot({
    required this.deviceId,
    required this.tracks,
    required this.deviceDayLedger,
    required this.deviceWorkDayLedger,
    required this.history,
    required this.deletedHistory,
    required this.timeSegments,
    required this.deletedTimeSegments,
    required this.interestSettings,
    this.collections = const [],
    this.workStates = const <PersistedSyncWorkRow>[],
  });

  final String deviceId;
  final List<PersistedSyncTrackRow> tracks;
  final Map<String, Map<String, int>> deviceDayLedger;
  final Map<String, Map<String, Map<String, int>>> deviceWorkDayLedger;
  final List<PersistedSyncHistoryRow> history;
  final Map<String, int> deletedHistory;
  final List<PersistedSyncTimeSegmentRow> timeSegments;
  final Map<String, int> deletedTimeSegments;
  final Map<String, String?> interestSettings;
  final List<PersistedCollectionRow> collections;
  final List<PersistedSyncWorkRow> workStates;
}

class PersistedCrossPlatformSyncApplyResult {
  const PersistedCrossPlatformSyncApplyResult({
    required this.updatedTrackPaths,
    required this.trackStatesMerged,
    required this.listeningDaysUpdated,
    required this.timeSegmentsMerged,
    this.updatedDetailTargets = const <(String, String)>{},
    this.collectionsMerged = 0,
    this.workStatesMerged = 0,
    this.historyChanged = false,
  });

  final Set<String> updatedTrackPaths;
  final int trackStatesMerged;
  final int listeningDaysUpdated;
  final int timeSegmentsMerged;
  final Set<(String, String)> updatedDetailTargets;
  final int collectionsMerged;
  final int workStatesMerged;
  final bool historyChanged;
}

extension AppDatabaseSync on AppDatabase {
  Future<String> ensureCrossPlatformSyncDeviceId(
    String Function() generateDeviceId,
  ) => _runDatabaseWrite((db) async {
    return db.transaction(
      (txn) => _ensureSyncDeviceIdInTxn(txn, generateDeviceId),
    );
  });

  Future<PersistedSyncTrackRow?> findSyncedTrackState({
    required String workKey,
    required String relativePath,
  }) async => (await findSyncedTrackStates(
    workKey: workKey,
    relativePaths: [relativePath],
  ))[relativePath];

  Future<Map<String, PersistedSyncTrackRow>> findSyncedTrackStates({
    required String workKey,
    required Iterable<String> relativePaths,
    String? legacyWorkKey,
  }) {
    final keys = {
      for (final relativePath in relativePaths)
        relativePath: ?CrossPlatformMediaIdentity.fromWorkAndRelativePath(
          workKey: workKey,
          relativePath: relativePath,
        ),
    };
    if (keys.isEmpty) return Future.value(const {});
    final needsLegacyMigration =
        legacyWorkKey != null && legacyWorkKey != workKey;
    Future<Map<String, PersistedSyncTrackRow>> loadFrom(
      DatabaseExecutor db,
    ) async {
      final rows = await db.query(
        'sync_track_states',
        where: 'work_key = ?',
        whereArgs: [workKey.trim()],
      );
      final exact = <String, PersistedSyncTrackRow>{};
      final byStem = <String, PersistedSyncTrackRow?>{};
      for (final row in rows) {
        final value = _syncTrackRowFromDb(row);
        exact[value.syncKey] = value;
        byStem[value.stemKey] = byStem.containsKey(value.stemKey)
            ? null
            : value;
      }
      return {
        for (final MapEntry(key: path, value: identity) in keys.entries)
          path: ?(exact[identity.syncKey] ?? byStem[identity.stemSyncKey]),
      };
    }

    if (needsLegacyMigration) {
      return _runDatabaseWrite((db) async {
        await db.transaction(
          (txn) => _migrateRemoteWorkKeys(txn, legacyWorkKey, workKey),
        );
        return loadFrom(db);
      });
    }
    return _runDatabaseRead(loadFrom);
  }

  Future<Map<String, int>> loadLatestWorkPlaybackTimes(
    Iterable<String> workKeys,
  ) {
    final keys = workKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return Future.value(const {});
    return _runDatabaseRead((db) async {
      final times = <String, int>{};
      for (final chunk in _stringChunks(keys)) {
        final placeholders = List.filled(chunk.length, '?').join(', ');
        final rows = await db.rawQuery(
          'SELECT work_key, MAX(last_played_at_ms) AS played_at_ms '
          'FROM sync_track_states '
          'WHERE work_key IN ($placeholders) AND last_played_at_ms > 0 '
          'GROUP BY work_key',
          chunk,
        );
        for (final row in rows) {
          times[row['work_key'] as String] = row['played_at_ms'] as int;
        }
      }
      return times;
    });
  }

  Future<void> saveRemoteTrackProgress({
    required String workKey,
    required String relativePath,
    required int positionMs,
    required int playedAtMs,
  }) => saveRemoteTrackProgressBatch([
    (
      workKey: workKey,
      relativePath: relativePath,
      positionMs: positionMs,
      playedAtMs: playedAtMs,
    ),
  ]);

  Future<void> saveRemoteTrackProgressBatch(
    Iterable<
      ({String workKey, String relativePath, int positionMs, int playedAtMs})
    >
    entries,
  ) async {
    final latestBySyncKey =
        <
          String,
          ({
            CrossPlatformTrackIdentity identity,
            int positionMs,
            int playedAtMs,
          })
        >{};
    for (final entry in entries) {
      final identity = CrossPlatformMediaIdentity.fromWorkAndRelativePath(
        workKey: entry.workKey,
        relativePath: entry.relativePath,
      );
      if (identity == null) continue;
      final existing = latestBySyncKey[identity.syncKey];
      if (existing == null || entry.playedAtMs >= existing.playedAtMs) {
        latestBySyncKey[identity.syncKey] = (
          identity: identity,
          positionMs: entry.positionMs,
          playedAtMs: entry.playedAtMs,
        );
      }
    }
    if (latestBySyncKey.isEmpty) return;

    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        final workKeys = <String>{
          for (final item in latestBySyncKey.values) item.identity.workKey,
        };
        final existingRows = await _queryWhereIn(
          txn,
          'sync_track_states',
          'work_key',
          workKeys,
        );
        final bySyncKey = <String, PersistedSyncTrackRow>{};
        final byWorkAndStem = <String, List<PersistedSyncTrackRow>>{};
        for (final row in existingRows) {
          final parsed = _syncTrackRowFromDb(row);
          bySyncKey[parsed.syncKey] = parsed;
          byWorkAndStem
              .putIfAbsent(
                '${parsed.workKey}\x1F${parsed.stemKey}',
                () => <PersistedSyncTrackRow>[],
              )
              .add(parsed);
        }

        final batch = txn.batch();
        var hasWrites = false;
        for (final item in latestBySyncKey.values) {
          final identity = item.identity;
          final stemMatches =
              byWorkAndStem['${identity.workKey}\x1F${identity.stemSyncKey}'];
          final existing =
              bySyncKey[identity.syncKey] ??
              (stemMatches != null && stemMatches.length == 1
                  ? stemMatches.first
                  : null);
          if (item.playedAtMs < (existing?.progressVersion ?? 0)) continue;
          batch.insert(
            'sync_track_states',
            _syncTrackRowToDb(
              PersistedSyncTrackRow(
                syncKey: identity.syncKey,
                workKey: identity.workKey,
                relativePath: identity.relativePath,
                stemKey: identity.stemSyncKey,
                positionMs: item.positionMs,
                lastPlayedAtMs: item.playedAtMs,
                isFavorite: existing?.isFavorite ?? false,
                favoriteUpdatedAtMs: existing?.favoriteUpdatedAtMs ?? 0,
                updatedAtMs: max(item.playedAtMs, existing?.updatedAtMs ?? 0),
              ),
            ),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          hasWrites = true;
        }
        if (hasWrites) {
          await batch.commit(noResult: true);
        }
      }),
    );
  }

  Future<PersistedSyncWorkRow?> findSyncedWorkState(String workKey) async =>
      (await findSyncedWorkStates([workKey]))[workKey.trim()];

  Future<Map<String, PersistedSyncWorkRow>> findSyncedWorkStates(
    Iterable<String> workKeys,
  ) {
    final keys = workKeys
        .map((key) => key.trim())
        .where((key) => key.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (keys.isEmpty) return Future.value(const {});
    return _runDatabaseRead(
      (db) async => {
        for (final row in await _queryWhereIn(
          db,
          'sync_work_states',
          'work_key',
          keys,
        ))
          row['work_key']! as String: _syncWorkRowFromDb(row),
      },
    );
  }

  Future<Map<String, String?>> loadSyncInterestSettings(
    Iterable<String> keys,
  ) => _runDatabaseRead((db) => _loadSyncInterestSettings(db, keys));

  Future<Set<(String, String)>> upsertSyncedWorkState(
    PersistedSyncWorkRow incoming,
  ) => _runDatabaseWrite((db) async {
    return db.transaction((txn) async {
      final writer = _SyncWriteBatch(txn);
      final res = await _mergeIncomingWorkStatesInTxn(
        txn,
        writer,
        <PersistedSyncWorkRow>[incoming],
      );
      await writer.flush();
      return res.updatedDetailTargets;
    });
  });

  Future<(Object, PersistedCrossPlatformSyncSnapshot?)>
  exportCrossPlatformSyncSnapshot({
    required String Function() generateDeviceId,
    required Iterable<String> interestSettingKeys,
    Object? skipIfRevision,
  }) async {
    final db = await _database;
    // total_changes covers local writes on the writer connection and
    // data_version covers writes by other connections.
    Future<Object> revision() async {
      final (changes, version) = await db.runWriteSync((syncDb) {
        return (
          sqliteFirstIntValue(syncDb.select('SELECT total_changes()')),
          sqliteFirstIntValue(syncDb.select('PRAGMA data_version')),
        );
      });
      return (db, changes, version);
    }

    if (skipIfRevision != null) {
      final current = await revision();
      if (current == skipIfRevision) return (current, null);
    }

    // Keep the write transaction minimal: only ensure the local device ID and
    // checkpoint the local listening ledgers before reading snapshot tables.
    final (deviceId, dayLedgers, workDayLedgers) = await db.transaction((
      txn,
    ) async {
      final id = await _ensureSyncDeviceIdInTxn(txn, generateDeviceId);
      final days = await _snapshotDayLedgerInTxn(txn, id);
      final workDays = await _snapshotWorkDayLedgerInTxn(txn, id);
      return (id, days, workDays);
    });

    // Concurrent writes during export must force a new snapshot on the next pass.
    final snapshotRevision = await revision();
    // Run all read-only snapshot export queries on the WAL read pool so sync
    // export never blocks user playback or favorite writes on the writer.
    final snapshot = await db.runRead(
      (readDb) => _exportSyncSnapshotFromExecutor(
        readDb,
        deviceId: deviceId,
        dayLedgers: dayLedgers,
        workDayLedgers: workDayLedgers,
        interestSettingKeys: interestSettingKeys,
      ),
    );
    return (snapshotRevision, snapshot);
  }

  Future<PersistedCrossPlatformSyncApplyResult?> applyCrossPlatformSyncData({
    required String Function() generateDeviceId,
    required List<PersistedSyncTrackRow> incomingTracks,
    required Map<String, Map<String, int>> incomingDeviceDayLedger,
    required Map<String, Map<String, Map<String, int>>>
    incomingDeviceWorkDayLedger,
    required List<PersistedSyncHistoryRow> incomingHistory,
    Map<String, int> incomingDeletedHistory = const {},
    required List<PersistedSyncTimeSegmentRow> incomingTimeSegments,
    required Map<String, int> incomingDeletedTimeSegments,
    required Map<String, String?> mergedInterestSettings,
    Map<String, String?>? expectedInterestSettings,
    List<PersistedCollectionRow> incomingCollections = const [],
    List<PersistedSyncWorkRow> incomingWorkStates =
        const <PersistedSyncWorkRow>[],
  }) => _runDatabaseWrite((db) async {
    final incomingTrackIdentities = incomingTracks.length < 256
        ? _prepareIncomingTrackIdentities(incomingTracks)
        : await compute(
            _prepareIncomingTrackIdentities,
            incomingTracks,
            debugLabel: 'prepare_incoming_sync_identities',
          );
    final matchingWorks = <String>{};
    final syncKeys = <String>{};
    for (final (_, identity) in incomingTrackIdentities) {
      matchingWorks.add(identity.workKey);
      syncKeys.add(identity.syncKey);
    }
    for (final row in incomingTimeSegments) {
      matchingWorks.add(row.workKey.trim());
    }
    for (final row in incomingHistory) {
      if (row.lastPlayedAtMs > 0 && _isPortableListeningWork(row.workKey)) {
        matchingWorks.add(row.workKey);
      }
    }
    matchingWorks.remove('');

    // Run full-library identity indexing on the WAL read pool (including
    // background compute()) before entering the SQLite write transaction so
    // unrelated DB reads and playback writes are not blocked by the writer.
    final localIndex = matchingWorks.isEmpty
        ? _LocalTrackIdentityIndex(const [])
        : await db.runRead(
            (readDb) async => _loadLocalTrackIdentityIndex(
              readDb,
              await _loadTargetRjMap(readDb),
              matchingWorks: matchingWorks,
            ),
          );

    final result = await db.transaction((txn) async {
      if (expectedInterestSettings != null) {
        final current = await _loadSyncInterestSettings(
          txn,
          expectedInterestSettings.keys,
        );
        if (!mapEquals(expectedInterestSettings, current)) return null;
      }
      final writer = _SyncWriteBatch(txn);
      final localDeviceId = await _ensureSyncDeviceIdInTxn(
        txn,
        generateDeviceId,
      );
      final localDayLedger = await _snapshotDayLedgerInTxn(txn, localDeviceId);
      final localWorkLedger = await _snapshotWorkDayLedgerInTxn(
        txn,
        localDeviceId,
      );

      // Refresh playback state for the small set of matched local tracks inside
      // the transaction so concurrent playback writes are never overwritten.
      if (localIndex.tracks.isNotEmpty) {
        final byId = <int, _LocalTrackSyncCandidate>{
          for (final item in localIndex.tracks) item.trackId: item,
        };
        final trackIds = byId.keys.toList(growable: false);
        for (var i = 0; i < trackIds.length; i += _sqliteInClauseBatchSize) {
          final chunk = trackIds.sublist(
            i,
            (i + _sqliteInClauseBatchSize).clamp(0, trackIds.length),
          );
          final placeholders = _sqlPlaceholders(chunk.length);
          final rows = await txn.rawQuery(
            'SELECT * FROM track_playback_state WHERE track_id IN ($placeholders)',
            chunk,
          );
          for (final row in rows) {
            final candidate = byId[(row['track_id'] as num).toInt()];
            if (candidate == null) continue;
            candidate
              ..positionMs =
                  (row['last_played_position_ms'] as num?)?.toInt() ?? 0
              ..lastPlayedAtMs = (row['last_played_at_ms'] as num?)?.toInt()
              ..progressUpdatedAtMs = row['progress_updated_at_ms'] as int?
              ..isFavorite = ((row['is_favorite'] as num?)?.toInt() ?? 0) != 0
              ..favoriteUpdatedAtMs =
                  (row['favorite_updated_at_ms'] as num?)?.toInt() ?? 0;
          }
        }
      }

      final existingSyncByKey = <String, PersistedSyncTrackRow>{
        for (final row in await _queryWhereIn(
          txn,
          'sync_track_states',
          'sync_key',
          syncKeys,
        ))
          row['sync_key']! as String: _syncTrackRowFromDb(row),
      };

      final updatedTrackPaths = <String>{};
      var trackStatesMerged = 0;
      for (final (incoming, identity) in incomingTrackIdentities) {
        if (writer.checkpoint() case final pause?) await pause;
        final currentSync = existingSyncByKey[identity.syncKey];
        final mergedRow = _mergeSyncTrack(identity, incoming, currentSync);
        if (!identical(currentSync, mergedRow)) {
          existingSyncByKey[identity.syncKey] = mergedRow;
          writer.batch.insert(
            'sync_track_states',
            _syncTrackRowToDb(mergedRow),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          trackStatesMerged++;
        }

        final merged = existingSyncByKey[identity.syncKey]!;
        final matchedLocalTracks = localIndex.findMatches(identity);
        for (final local in matchedLocalTracks) {
          if (writer.checkpoint() case final pause?) await pause;
          if (_applyTrackState(writer.batch, local, merged)) {
            updatedTrackPaths.add(local.path);
          }
        }
      }

      // Merge per-device G-Counter listening ledgers without double-counting,
      // reusing the ledger snapshots already materialized above.
      final dayDeltas = <String, int>{};
      for (final entry in incomingDeviceDayLedger.entries) {
        final peerId = entry.key;
        final peerMap = localDayLedger.putIfAbsent(
          peerId,
          () => <String, int>{},
        );
        for (final dayEntry in entry.value.entries) {
          if (writer.checkpoint() case final pause?) await pause;
          final date = dayEntry.key;
          final incomingMs = dayEntry.value;
          if (incomingMs <= 0) continue;
          final prevMs = peerMap[date] ?? 0;
          if (incomingMs > prevMs) {
            dayDeltas[date] = (dayDeltas[date] ?? 0) + (incomingMs - prevMs);
            peerMap[date] = incomingMs;
            writer.batch.insert(
              'sync_listening_day_ledger',
              <String, Object?>{
                'device_id': peerId,
                'date': date,
                'milliseconds': incomingMs,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }

      final existingDays = dayDeltas.isEmpty
          ? const <String>{}
          : await _loadExistingListeningDays(txn, dayDeltas.keys.toList());
      for (final entry in dayDeltas.entries) {
        if (writer.checkpoint() case final pause?) await pause;
        if (existingDays.contains(entry.key)) {
          writer.batch.rawUpdate(
            'UPDATE listening_days SET milliseconds = milliseconds + ? WHERE date = ?',
            [entry.value, entry.key],
          );
        } else {
          writer.batch.insert('listening_days', <String, Object?>{
            'date': entry.key,
            'milliseconds': entry.value,
          });
        }
      }

      final workDeltasByDate = <String, Map<String, int>>{};
      for (final devEntry in incomingDeviceWorkDayLedger.entries) {
        final peerId = devEntry.key;
        final peerDates = localWorkLedger.putIfAbsent(
          peerId,
          () => <String, Map<String, int>>{},
        );
        for (final dateEntry in devEntry.value.entries) {
          final date = dateEntry.key;
          final peerWorks = peerDates.putIfAbsent(date, () => <String, int>{});
          for (final workEntry in dateEntry.value.entries) {
            if (writer.checkpoint() case final pause?) await pause;
            final wk = workEntry.key;
            final incomingMs = workEntry.value;
            if (incomingMs <= 0) continue;
            final prevMs = peerWorks[wk] ?? 0;
            if (incomingMs > prevMs) {
              final delta = incomingMs - prevMs;
              peerWorks[wk] = incomingMs;
              workDeltasByDate.putIfAbsent(date, () => <String, int>{})[wk] =
                  (workDeltasByDate[date]?[wk] ?? 0) + delta;
              writer.batch.insert(
                'sync_listening_work_ledger',
                <String, Object?>{
                  'device_id': peerId,
                  'date': date,
                  'work_key': wk,
                  'milliseconds': incomingMs,
                },
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            }
          }
        }
      }

      if (workDeltasByDate.isNotEmpty) {
        final existingWorkDays = await _loadExistingListeningWorkDays(
          txn,
          workDeltasByDate,
        );
        for (final dateEntry in workDeltasByDate.entries) {
          final date = dateEntry.key;
          final existingForDate = existingWorkDays[date];
          for (final workEntry in dateEntry.value.entries) {
            if (writer.checkpoint() case final pause?) await pause;
            if (existingForDate != null &&
                existingForDate.contains(workEntry.key)) {
              writer.batch.rawUpdate(
                'UPDATE listening_work_days SET milliseconds = milliseconds + ? '
                'WHERE date = ? AND work_key = ?',
                [workEntry.value, date, workEntry.key],
              );
            } else {
              writer.batch.insert('listening_work_days', <String, Object?>{
                'date': date,
                'work_key': workEntry.key,
                'milliseconds': workEntry.value,
              });
            }
          }
        }
      }

      final historyChanged = await _mergeListeningHistory(
        txn,
        writer,
        localIndex,
        incomingHistory,
        incomingDeletedHistory,
      );

      // Merge time segment tombstones & labels scoped to incoming IDs.
      final incomingSegmentIds = <String>{
        ...incomingDeletedTimeSegments.keys,
        for (final seg in incomingTimeSegments) seg.id,
      };
      final deletedById = <String, int>{};
      final labelUpdatedById = <String, int>{};
      if (incomingSegmentIds.isNotEmpty) {
        for (final row in await _queryWhereIn(
          txn,
          'sync_deleted_time_segments',
          'id',
          incomingSegmentIds,
        )) {
          if (writer.checkpoint() case final pause?) await pause;
          deletedById[row['id'] as String] = (row['deleted_at_ms'] as num)
              .toInt();
        }
        for (final row in await _queryWhereIn(
          txn,
          'time_segment_labels',
          'id',
          incomingSegmentIds,
          columns: const ['id', 'updated_at_ms'],
        )) {
          if (writer.checkpoint() case final pause?) await pause;
          labelUpdatedById[row['id'] as String] = (row['updated_at_ms'] as num)
              .toInt();
        }
      }

      var timeSegmentsMerged = 0;
      for (final entry in incomingDeletedTimeSegments.entries) {
        if (writer.checkpoint() case final pause?) await pause;
        final id = entry.key;
        final deletedAt = entry.value;
        final prevDeleted = deletedById[id] ?? -1;
        if (deletedAt > prevDeleted) {
          deletedById[id] = deletedAt;
          writer.batch.insert(
            'sync_deleted_time_segments',
            <String, Object?>{'id': id, 'deleted_at_ms': deletedAt},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        final existingLabelTs = labelUpdatedById[id];
        if (existingLabelTs != null && deletedAt >= existingLabelTs) {
          writer.batch.delete(
            'time_segment_labels',
            where: 'id = ?',
            whereArgs: [id],
          );
          labelUpdatedById.remove(id);
          timeSegmentsMerged++;
        }
      }

      for (final seg in incomingTimeSegments) {
        if (writer.checkpoint() case final pause?) await pause;
        final tombstoneTs = deletedById[seg.id];
        if (tombstoneTs != null && tombstoneTs >= seg.updatedAtMs) continue;
        final existingTs = labelUpdatedById[seg.id];
        if (existingTs != null && existingTs >= seg.updatedAtMs) continue;

        final identity = CrossPlatformMediaIdentity.fromWorkAndRelativePath(
          workKey: seg.workKey,
          relativePath: seg.relativePath,
        );
        if (identity == null) continue;
        final matchedLocal = localIndex.findMatches(identity);
        final resolvedTrackKey = matchedLocal.isNotEmpty
            ? PathMatcher.normalize(matchedLocal.first.path)
            : identity.timeSegmentTrackKey;
        final record = TimeSegmentLabelRecord(
          id: seg.id,
          trackKey: resolvedTrackKey,
          name: seg.name,
          startMs: seg.startMs,
          endMs: seg.endMs,
          colorValue: seg.colorValue,
          createdAtMs: seg.createdAtMs,
          updatedAtMs: seg.updatedAtMs,
        );
        writer.batch.insert(
          'time_segment_labels',
          _timeSegmentLabelRow(record, identity),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        if (tombstoneTs != null) {
          writer.batch.delete(
            'sync_deleted_time_segments',
            where: 'id = ?',
            whereArgs: [seg.id],
          );
          deletedById.remove(seg.id);
        }
        labelUpdatedById[seg.id] = seg.updatedAtMs;
        timeSegmentsMerged++;
      }

      for (final entry in mergedInterestSettings.entries) {
        if (writer.checkpoint() case final pause?) await pause;
        if (entry.value == null) {
          writer.batch.delete(
            'app_kv_settings',
            where: 'key = ?',
            whereArgs: [entry.key],
          );
        } else {
          writer.batch.insert('app_kv_settings', <String, Object?>{
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }

      final workMerge = incomingWorkStates.isEmpty
          ? (updatedDetailTargets: const <(String, String)>{}, mergedCount: 0)
          : await _mergeIncomingWorkStatesInTxn(
              txn,
              writer,
              incomingWorkStates,
            );

      await writer.flush();
      return PersistedCrossPlatformSyncApplyResult(
        updatedTrackPaths: updatedTrackPaths,
        trackStatesMerged: trackStatesMerged,
        listeningDaysUpdated: dayDeltas.length,
        timeSegmentsMerged: timeSegmentsMerged,
        updatedDetailTargets: workMerge.updatedDetailTargets,
        collectionsMerged: await _mergeCollections(txn, incomingCollections),
        workStatesMerged: workMerge.mergedCount,
        historyChanged: historyChanged,
      );
    });
    if ((result?.collectionsMerged ?? 0) > 0) _collectionChanges.add(null);
    if ((result?.timeSegmentsMerged ?? 0) > 0) {
      _hasPortableTimeSegmentLabels = null;
    }
    return result;
  });
}

Map<String, Object?>? _computeTrackStateRow(
  _LocalTrackSyncCandidate local,
  PersistedSyncTrackRow merged,
) {
  final applyProgress = merged.progressVersion > local.progressVersion;
  final applyRecency =
      (merged.lastPlayedAtMs ?? 0) > (local.lastPlayedAtMs ?? 0);
  final applyFavorite = _isNewerFavorite(
    merged.favoriteUpdatedAtMs,
    merged.isFavorite,
    local.favoriteUpdatedAtMs,
    local.isFavorite,
  );
  if (!applyProgress && !applyRecency && !applyFavorite) return null;
  if (applyProgress) {
    local.positionMs = merged.positionMs;
    local.progressUpdatedAtMs = merged.progressUpdatedAtMs;
  }
  if (applyRecency) local.lastPlayedAtMs = merged.lastPlayedAtMs;
  if (applyFavorite) {
    local.isFavorite = merged.isFavorite;
    local.favoriteUpdatedAtMs = merged.favoriteUpdatedAtMs;
  }
  return <String, Object?>{
    'track_id': local.trackId,
    'last_played_position_ms': local.positionMs,
    'last_played_at_ms': local.lastPlayedAtMs,
    'progress_updated_at_ms': local.progressUpdatedAtMs,
    'is_favorite': local.isFavorite ? 1 : 0,
    'favorite_updated_at_ms': local.favoriteUpdatedAtMs,
  };
}

bool _applyTrackState(
  Batch batch,
  _LocalTrackSyncCandidate local,
  PersistedSyncTrackRow merged,
) {
  final row = _computeTrackStateRow(local, merged);
  if (row == null) return false;
  batch.insert(
    'track_playback_state',
    row,
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  return true;
}

bool _applyTrackStateSync(
  SyncSqliteDatabase db,
  _LocalTrackSyncCandidate local,
  PersistedSyncTrackRow merged,
) {
  final row = _computeTrackStateRow(local, merged);
  if (row == null) return false;
  db.insert(
    'track_playback_state',
    row,
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  return true;
}

// A peer shard may already be checkpointed before its files are first scanned.
Set<String> _restoreScannedPlaybackSync(
  SyncSqliteDatabase db,
  List<String> paths,
) {
  if (paths.isEmpty ||
      db.select('SELECT 1 FROM sync_track_states LIMIT 1').isEmpty) {
    return const {};
  }
  final updated = <String>{};
  for (final chunk in _stringChunks(paths)) {
    final index = _loadLocalTrackIdentityIndexSync(db, null, paths: chunk);
    final states = _queryWhereInSync(
      db,
      'sync_track_states',
      'work_key',
      index.byWorkKey.keys,
    );
    final exact = <String, PersistedSyncTrackRow>{};
    final byStem = <String, PersistedSyncTrackRow?>{};
    for (final row in states) {
      final state = _syncTrackRowFromDb(row);
      exact[state.syncKey] = state;
      byStem[state.stemKey] = byStem.containsKey(state.stemKey) ? null : state;
    }
    for (final item in index.tracks) {
      final key = item.identity;
      final state =
          exact[key.syncKey] ??
          (index.byStemKey[key.stemSyncKey]?.length == 1
              ? byStem[key.stemSyncKey]
              : null);
      if (state != null && _applyTrackStateSync(db, item, state)) {
        updated.add(item.path);
      }
    }
  }
  return updated;
}

final _localHistoryPath = RegExp(
  r'(^[/\\]|[a-z]:[/\\]|(?:content|file):[/\\]|\\\\)',
  caseSensitive: false,
);

String _portableHistoryText(String value) =>
    _localHistoryPath.hasMatch(value.trim()) ? '' : value.trim();

String? _portableHistoryCover(String? value) {
  final uri = Uri.tryParse(value ?? '');
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  return value;
}

bool _isPortableListeningWork(String key) =>
    key.startsWith('rj:') || key.startsWith('asmr:');

List<(PersistedSyncTrackRow, CrossPlatformTrackIdentity)>
_prepareIncomingTrackIdentities(List<PersistedSyncTrackRow> tracks) => [
  for (final row in tracks)
    if (CrossPlatformMediaIdentity.fromWorkAndRelativePath(
          workKey: row.workKey,
          relativePath: row.relativePath,
        )
        case final identity?)
      (row, identity),
];

// Each flush executes inside the same SQLite transaction on the writer worker
// isolate. Bounded batches limit per-IPC payload size without stalling UI.
final class _SyncWriteBatch {
  _SyncWriteBatch(this._txn) : batch = _txn.batch();

  final Transaction _txn;
  Batch batch;

  Future<void>? checkpoint() {
    if (batch.length >= 256) return flush();
    return null;
  }

  Future<void> flush() async {
    if (batch.length != 0) {
      await batch.commit(noResult: true);
      batch = _txn.batch();
    }
  }
}

Future<bool> _mergeListeningHistory(
  Transaction txn,
  _SyncWriteBatch writer,
  _LocalTrackIdentityIndex localIndex,
  List<PersistedSyncHistoryRow> incoming,
  Map<String, int> deleted,
) async {
  final incomingByKey = <String, PersistedSyncHistoryRow>{};
  final keys = <String>{};
  for (final row in incoming) {
    if (writer.checkpoint() case final pause?) await pause;
    if (row.lastPlayedAtMs > 0 && _isPortableListeningWork(row.workKey)) {
      incomingByKey[row.workKey] = row;
      keys.add(row.workKey);
    }
  }
  for (final key in deleted.keys) {
    if (writer.checkpoint() case final pause?) await pause;
    if (_isPortableListeningWork(key)) keys.add(key);
  }
  if (keys.isEmpty) return false;
  final edits = await _loadListeningHistoryEdits(txn, keys);
  final currentPlayed = <String, int>{
    for (final row in await _queryWhereIn(
      txn,
      'listening_history',
      'work_key',
      keys,
      columns: const ['work_key', 'last_played_at_ms'],
    ))
      row['work_key']! as String: row['last_played_at_ms']! as int,
  };
  var changed = false;
  var newestEdit = 0;
  for (final workKey in keys) {
    if (writer.checkpoint() case final pause?) await pause;
    final item = incomingByKey[workKey];
    final playedAt = currentPlayed[workKey];
    final edit = edits[workKey];
    final localMs = max(playedAt ?? 0, edit?.updatedAtMs ?? 0);
    final deletedAt = deleted[workKey] ?? 0;
    final incomingMs = item?.updatedAtMs ?? item?.lastPlayedAtMs ?? 0;
    if (deletedAt > 0 && deletedAt >= incomingMs && deletedAt >= localMs) {
      if (deletedAt == localMs && edit?.deleted == true && playedAt == null) {
        continue;
      }
      writer.batch.insert(
        'sync_listening_history_edits',
        {'work_key': workKey, 'updated_at_ms': deletedAt, 'deleted': 1},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      newestEdit = max(newestEdit, deletedAt);
      if (playedAt != null) {
        writer.batch.delete(
          'listening_history',
          where: 'work_key = ?',
          whereArgs: [workKey],
        );
        changed = true;
      }
    } else if (item != null && incomingMs > localMs) {
      if (playedAt == null) {
        final local = localIndex.firstForWorkKey(workKey);
        final track = MusicTrack(
          path: local?.path ?? workKey,
          displayName: local?.displayName ?? _portableHistoryText(item.title),
          groupKey: local?.groupKey ?? workKey,
          groupTitle: _portableHistoryText(item.title),
          groupSubtitle: _portableHistoryText(item.subtitle),
          isSingle: false,
          remoteCoverUrl: _portableHistoryCover(item.remoteCoverUrl),
        );
        writer.batch.insert(
          'listening_history',
          _listeningHistoryRowFromTrack(
            workKey,
            track,
            lastPlayedAtMs: item.lastPlayedAtMs,
            legacyOrder: 0,
          ),
        );
        changed = true;
      } else if (item.lastPlayedAtMs > playedAt) {
        writer.batch.update(
          'listening_history',
          {'last_played_at_ms': item.lastPlayedAtMs},
          where: 'work_key = ?',
          whereArgs: [workKey],
        );
        changed = true;
      }
      if (incomingMs > item.lastPlayedAtMs) {
        newestEdit = max(newestEdit, incomingMs);
        writer.batch.insert(
          'sync_listening_history_edits',
          {'work_key': workKey, 'updated_at_ms': incomingMs, 'deleted': 0},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }
  if (newestEdit > 0) {
    writer.batch.rawInsert(
      'INSERT OR REPLACE INTO app_kv_settings (key, value) '
      'VALUES (?, MAX(?, COALESCE((SELECT CAST(value AS INTEGER) '
      'FROM app_kv_settings WHERE key = ?), 0)))',
      [_listeningHistoryEditedAtKey, newestEdit, _listeningHistoryEditedAtKey],
    );
  }
  return changed;
}

Future<PersistedCrossPlatformSyncSnapshot> _exportSyncSnapshotInTxn(
  Transaction txn, {
  required String Function() generateDeviceId,
  required Iterable<String> interestSettingKeys,
}) async {
  final deviceId = await _ensureSyncDeviceIdInTxn(txn, generateDeviceId);
  final dayLedgers = await _snapshotDayLedgerInTxn(txn, deviceId);
  final workDayLedgers = await _snapshotWorkDayLedgerInTxn(txn, deviceId);
  return _exportSyncSnapshotFromExecutor(
    txn,
    deviceId: deviceId,
    dayLedgers: dayLedgers,
    workDayLedgers: workDayLedgers,
    interestSettingKeys: interestSettingKeys,
  );
}

Future<PersistedCrossPlatformSyncSnapshot> _exportSyncSnapshotFromExecutor(
  DatabaseExecutor db, {
  required String deviceId,
  required Map<String, Map<String, int>> dayLedgers,
  required Map<String, Map<String, Map<String, int>>> workDayLedgers,
  required Iterable<String> interestSettingKeys,
}) async {
  final rawLabels = await db.query('time_segment_labels');
  final (:rjByTargetKey, :rjDetailTargets) = await _loadTargetRjMapAndTargets(
    db,
  );
  final localTrackIndex = await _loadLocalTrackIdentityIndex(
    db,
    rjByTargetKey,
    onlyWithSyncState: true,
  );

  final trackStatesBySyncKey = <String, PersistedSyncTrackRow>{};
  final storedSyncRows = await db.query('sync_track_states');
  for (final row in storedSyncRows) {
    final parsed = _syncTrackRowFromDb(row);
    trackStatesBySyncKey[parsed.syncKey] = parsed;
  }

  for (final item in localTrackIndex.tracks) {
    if (item.positionMs <= 0 &&
        (item.lastPlayedAtMs == null || item.lastPlayedAtMs! <= 0) &&
        item.progressVersion <= 0 &&
        item.favoriteUpdatedAtMs <= 0 &&
        !item.isFavorite) {
      continue;
    }
    final existing = trackStatesBySyncKey[item.identity.syncKey];
    final preferLocalProgress =
        existing == null || item.progressVersion >= existing.progressVersion;
    final preferLocalFavorite =
        existing == null ||
        _isNewerFavorite(
          item.favoriteUpdatedAtMs,
          item.isFavorite,
          existing.favoriteUpdatedAtMs,
          existing.isFavorite,
        );
    final favTs = max(
      item.favoriteUpdatedAtMs,
      existing?.favoriteUpdatedAtMs ?? 0,
    );
    final updatedAt = max(
      max(item.progressVersion, favTs),
      existing?.updatedAtMs ?? 0,
    );

    trackStatesBySyncKey[item.identity.syncKey] = PersistedSyncTrackRow(
      syncKey: item.identity.syncKey,
      workKey: item.identity.workKey,
      relativePath: item.identity.relativePath,
      stemKey: item.identity.stemSyncKey,
      positionMs: preferLocalProgress ? item.positionMs : existing.positionMs,
      lastPlayedAtMs:
          (item.lastPlayedAtMs ?? 0) > (existing?.lastPlayedAtMs ?? 0)
          ? item.lastPlayedAtMs
          : existing?.lastPlayedAtMs,
      progressUpdatedAtMs: preferLocalProgress
          ? item.progressUpdatedAtMs
          : existing.progressUpdatedAtMs,
      isFavorite: preferLocalFavorite ? item.isFavorite : existing.isFavorite,
      favoriteUpdatedAtMs: favTs,
      updatedAtMs: updatedAt,
    );
  }

  final rawHistory = await db.rawQuery('''
    SELECT h.*, e.updated_at_ms AS edit_updated_at_ms
    FROM listening_history h
    LEFT JOIN sync_listening_history_edits e ON e.work_key = h.work_key
    WHERE h.work_key LIKE 'rj:%' OR h.work_key LIKE 'asmr:%'
    ORDER BY h.last_played_at_ms DESC LIMIT 500
  ''');
  final history = <PersistedSyncHistoryRow>[];
  for (final row in rawHistory) {
    final workKey = row['work_key'] as String? ?? '';
    final lastPlayedAtMs = (row['last_played_at_ms'] as num?)?.toInt() ?? 0;
    if (lastPlayedAtMs <= 0) continue;
    final rawGroupTitle = (row['group_title'] as String? ?? '').trim();
    final rawDisplayName = (row['display_name'] as String? ?? '').trim();
    final title = rawGroupTitle.isNotEmpty
        ? rawGroupTitle
        : (rawDisplayName.isNotEmpty ? rawDisplayName : workKey);
    final subtitle = (row['group_subtitle'] as String? ?? '').trim();
    final remoteCoverUrl = row['remote_cover_url'] as String?;
    history.add(
      PersistedSyncHistoryRow(
        workKey: workKey,
        title: _portableHistoryText(title).isEmpty ? workKey : title,
        subtitle: _portableHistoryText(subtitle),
        remoteCoverUrl: _portableHistoryCover(remoteCoverUrl),
        lastPlayedAtMs: lastPlayedAtMs,
        updatedAtMs: switch (row['edit_updated_at_ms']) {
          final int editedAt when editedAt > lastPlayedAtMs => editedAt,
          _ => null,
        },
      ),
    );
  }
  final deletedHistory = <String, int>{
    for (final row in await db.rawQuery('''
      SELECT e.work_key, e.updated_at_ms
      FROM sync_listening_history_edits e
      LEFT JOIN listening_history h ON h.work_key = e.work_key
      WHERE e.deleted = 1 AND h.work_key IS NULL
    '''))
      if (_isPortableListeningWork(row['work_key']! as String))
        row['work_key']! as String: row['updated_at_ms']! as int,
  };

  // Reuse stored portable_track_key directly; only fall back to scanning
  // `tracks` for legacy labels that have no portable key stored yet.
  final unresolvedLabelPaths = <String>{};
  for (final row in rawLabels) {
    final storedPortable = row['portable_track_key'] as String?;
    if (_resolveIdentityFromPortableKey(storedPortable) != null) continue;
    final trackKey = row['track_key'] as String? ?? '';
    if (trackKey.isEmpty) continue;
    if (_resolveIdentityForLabelTrackKey(trackKey) != null) continue;
    unresolvedLabelPaths.add(PathMatcher.equivalenceKey(trackKey));
  }
  final labelIdentities = unresolvedLabelPaths.isEmpty
      ? const <String, CrossPlatformTrackIdentity>{}
      : await _loadSyncLabelTrackIdentities(
          db,
          rjByTargetKey,
          unresolvedLabelPaths,
        );
  final segments = <PersistedSyncTimeSegmentRow>[];
  for (final row in rawLabels) {
    final trackKey = row['track_key'] as String? ?? '';
    final resolvedIdentity =
        _resolveIdentityFromPortableKey(row['portable_track_key'] as String?) ??
        _resolveIdentityForLabelTrackKey(trackKey, labelIdentities);
    if (resolvedIdentity == null) continue;
    segments.add(
      PersistedSyncTimeSegmentRow(
        id: row['id'] as String,
        workKey: resolvedIdentity.workKey,
        relativePath: resolvedIdentity.relativePath,
        name: row['name'] as String,
        startMs: (row['start_ms'] as num).toInt(),
        endMs: (row['end_ms'] as num).toInt(),
        colorValue: (row['color_value'] as num).toInt(),
        createdAtMs: (row['created_at_ms'] as num).toInt(),
        updatedAtMs: (row['updated_at_ms'] as num).toInt(),
      ),
    );
  }

  final deletedRows = await db.query('sync_deleted_time_segments');
  final deletedSegments = <String, int>{
    for (final row in deletedRows)
      row['id'] as String: (row['deleted_at_ms'] as num).toInt(),
  };

  final interestSettings = await _loadSyncInterestSettings(
    db,
    interestSettingKeys,
  );
  final workStatesByKey = await _collectSyncWorkStatesInTxn(
    db,
    rjDetailTargets: rjDetailTargets,
  );

  return PersistedCrossPlatformSyncSnapshot(
    deviceId: deviceId,
    tracks: trackStatesBySyncKey.values.toList(growable: false),
    deviceDayLedger: dayLedgers,
    deviceWorkDayLedger: workDayLedgers,
    history: history,
    deletedHistory: deletedHistory,
    timeSegments: segments,
    deletedTimeSegments: deletedSegments,
    interestSettings: interestSettings,
    collections: await _portableCollections(db),
    workStates: workStatesByKey.values.toList(growable: false),
  );
}

Future<Map<String, String?>> _loadSyncInterestSettings(
  DatabaseExecutor db,
  Iterable<String> keys,
) async {
  final settings = <String, String?>{for (final key in keys) key: null};
  for (final row in await _queryWhereIn(
    db,
    'app_kv_settings',
    'key',
    settings.keys,
  )) {
    settings[row['key'] as String] = row['value'] as String?;
  }
  return settings;
}

Future<String> _ensureSyncDeviceIdInTxn(
  Transaction txn,
  String Function() generateDeviceId,
) async {
  final rows = await txn.query(
    'app_kv_settings',
    columns: const ['value'],
    where: 'key = ?',
    whereArgs: [_crossPlatformSyncDeviceIdKey],
    limit: 1,
  );
  final existing = rows.firstOrNull?['value'] as String?;
  if (existing != null && existing.trim().isNotEmpty) return existing.trim();
  final created = generateDeviceId();
  await txn.insert('app_kv_settings', <String, Object?>{
    'key': _crossPlatformSyncDeviceIdKey,
    'value': created,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  return created;
}

Future<
  ({Map<String, String> rjByTargetKey, List<(String, String)> rjDetailTargets})
>
_loadTargetRjMapAndTargets(DatabaseExecutor db) async {
  final rows = await db.query(
    'audio_details',
    columns: const ['target_type', 'target_path', 'rj_code'],
    where: "rj_code != ''",
  );
  final map = <String, String>{};
  final targets = <(String, String)>[];
  for (final row in rows) {
    final targetType = row['target_type'] as String? ?? '';
    final targetPath = row['target_path'] as String? ?? '';
    if (targetType.isNotEmpty && targetPath.isNotEmpty) {
      targets.add((targetType, targetPath));
    }
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(
      row['rj_code'] as String?,
    );
    if (targetPath.isNotEmpty && rj != null) {
      map[PathMatcher.equivalenceKey(targetPath)] = rj;
    }
  }
  return (rjByTargetKey: map, rjDetailTargets: targets);
}

CrossPlatformTrackIdentity? _resolveIdentityFromPortableKey(String? key) {
  if (key == null || key.isEmpty) return null;
  final sep = key.indexOf('::');
  if (sep <= 0 || sep + 2 >= key.length) return null;
  return CrossPlatformMediaIdentity.fromWorkAndRelativePath(
    workKey: key.substring(0, sep),
    relativePath: key.substring(sep + 2),
  );
}

Map<String, String> _loadTargetRjMapSync(
  SyncSqliteDatabase db, {
  Iterable<String>? targets,
}) {
  const fields = ['target_path', 'rj_code'];
  final rows = targets == null
      ? db.select("SELECT target_path, rj_code FROM audio_details WHERE rj_code != ''")
      : _queryWhereInSync(
          db,
          'audio_details',
          'target_path',
          targets,
          columns: fields,
          extraWhere:
              "target_type IN ('libraryRootFolder', 'singleAudioFile') "
              "AND rj_code != ''",
        );
  final map = <String, String>{};
  for (final row in rows) {
    final targetPath = row['target_path'] as String? ?? '';
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(
      row['rj_code'] as String?,
    );
    if (targetPath.isNotEmpty && rj != null) {
      map[PathMatcher.equivalenceKey(targetPath)] = rj;
    }
  }
  return map;
}

Future<Map<String, String>> _loadTargetRjMap(
  DatabaseExecutor db, {
  Iterable<String>? targets,
}) async {
  const fields = ['target_path', 'rj_code'];
  final rows = targets == null
      ? await db.query('audio_details', columns: fields, where: "rj_code != ''")
      : await _queryWhereIn(
          db,
          'audio_details',
          'target_path',
          targets,
          columns: fields,
          extraWhere:
              "target_type IN ('libraryRootFolder', 'singleAudioFile') "
              "AND rj_code != ''",
        );
  final map = <String, String>{};
  for (final row in rows) {
    final targetPath = row['target_path'] as String? ?? '';
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(
      row['rj_code'] as String?,
    );
    if (targetPath.isNotEmpty && rj != null) {
      map[PathMatcher.equivalenceKey(targetPath)] = rj;
    }
  }
  return map;
}

// A legacy key embeds the local source ID. Only a known catalogue entry can
// map it to a portable identity, so re-key it on first playback of that work.
Future<void> _migrateRemoteWorkKeys(
  Transaction txn,
  String legacy,
  String workKey,
) async {
  final previous = await txn.query(
    'sync_track_states',
    where: 'work_key = ?',
    whereArgs: [legacy],
  );
  final labels = await txn.query(
    'time_segment_labels',
    columns: ['id', 'track_key'],
    where: 'track_key >= ? AND track_key < ?',
    whereArgs: ['$legacy::', '$legacy:;'],
  );
  if (previous.isEmpty && labels.isEmpty) return;
  final batch = txn.batch();
  if (previous.isNotEmpty) {
    final existing = {
      for (final row in await txn.query(
        'sync_track_states',
        where: 'work_key = ?',
        whereArgs: [workKey],
      ))
        row['sync_key']! as String: _syncTrackRowFromDb(row),
    };
    for (final old in previous.map(_syncTrackRowFromDb)) {
      final identity = CrossPlatformMediaIdentity.fromWorkAndRelativePath(
        workKey: workKey,
        relativePath: old.relativePath,
      );
      if (identity == null) continue;
      final current = existing[identity.syncKey];
      final merged = _mergeSyncTrack(identity, old, current);
      if (!identical(merged, current)) {
        batch.insert(
          'sync_track_states',
          _syncTrackRowToDb(merged),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        existing[identity.syncKey] = merged;
      }
      batch.delete(
        'sync_track_states',
        where: 'sync_key = ?',
        whereArgs: [old.syncKey],
      );
    }
  }
  for (final row in labels) {
    final key = row['track_key']! as String;
    final identity = CrossPlatformMediaIdentity.fromWorkAndRelativePath(
      workKey: workKey,
      relativePath: key.substring(legacy.length + 2),
    );
    if (identity == null) continue;
    batch.update(
      'time_segment_labels',
      {
        'track_key': identity.timeSegmentTrackKey,
        'track_match_key': PathMatcher.equivalenceKey(
          identity.timeSegmentTrackKey,
        ),
        ..._timeSegmentPortableKeyFields(identity),
      },
      where: 'id = ?',
      whereArgs: [row['id']],
    );
  }
  await batch.commit(noResult: true);
}

PersistedSyncTrackRow _mergeSyncTrack(
  CrossPlatformTrackIdentity identity,
  PersistedSyncTrackRow incoming,
  PersistedSyncTrackRow? current,
) {
  final progress =
      current == null || incoming.progressVersion > current.progressVersion
      ? incoming
      : current;
  final favorite =
      current == null ||
          _isNewerFavorite(
            incoming.favoriteUpdatedAtMs,
            incoming.isFavorite,
            current.favoriteUpdatedAtMs,
            current.isFavorite,
          )
      ? incoming
      : current;
  final playedAt =
      (incoming.lastPlayedAtMs ?? 0) > (current?.lastPlayedAtMs ?? 0)
      ? incoming.lastPlayedAtMs
      : current?.lastPlayedAtMs;
  if (current != null &&
      identical(progress, current) &&
      identical(favorite, current) &&
      current.lastPlayedAtMs == playedAt) {
    return current;
  }
  return PersistedSyncTrackRow(
    syncKey: identity.syncKey,
    workKey: identity.workKey,
    relativePath: identity.relativePath,
    stemKey: identity.stemSyncKey,
    positionMs: progress.positionMs,
    lastPlayedAtMs: playedAt,
    progressUpdatedAtMs: progress.progressUpdatedAtMs,
    isFavorite: favorite.isFavorite,
    favoriteUpdatedAtMs: favorite.favoriteUpdatedAtMs,
    updatedAtMs: max(incoming.updatedAtMs, current?.updatedAtMs ?? 0),
  );
}

bool _isNewerFavorite(
  int incomingMs,
  bool incomingValue,
  int currentMs,
  bool currentValue,
) =>
    incomingMs > currentMs ||
    (incomingMs == currentMs &&
        incomingValue != currentValue &&
        (incomingMs > 0 ? !incomingValue : incomingValue));

class _LocalTrackSyncCandidate {
  _LocalTrackSyncCandidate({
    required this.trackId,
    required this.path,
    required this.displayName,
    required this.groupKey,
    required this.identity,
    required this.positionMs,
    required this.lastPlayedAtMs,
    required this.progressUpdatedAtMs,
    required this.isFavorite,
    required this.favoriteUpdatedAtMs,
  });

  final int trackId;
  final String path;
  final String displayName;
  final String groupKey;
  final CrossPlatformTrackIdentity identity;
  int positionMs;
  int? lastPlayedAtMs;
  int? progressUpdatedAtMs;
  int get progressVersion => progressUpdatedAtMs ?? lastPlayedAtMs ?? 0;
  bool isFavorite;
  int favoriteUpdatedAtMs;
}

class _LocalTrackIdentityIndex {
  _LocalTrackIdentityIndex(this.tracks) {
    for (final track in tracks) {
      bySyncKey
          .putIfAbsent(
            track.identity.syncKey,
            () => <_LocalTrackSyncCandidate>[],
          )
          .add(track);
      byStemKey
          .putIfAbsent(
            track.identity.stemSyncKey,
            () => <_LocalTrackSyncCandidate>[],
          )
          .add(track);
      byNormalizedPath[PathMatcher.equivalenceKey(track.path)] = track.identity;
      byWorkKey.putIfAbsent(track.identity.workKey, () => track);
    }
  }

  final List<_LocalTrackSyncCandidate> tracks;
  final Map<String, List<_LocalTrackSyncCandidate>> bySyncKey = {};
  final Map<String, List<_LocalTrackSyncCandidate>> byStemKey = {};
  final Map<String, CrossPlatformTrackIdentity> byNormalizedPath = {};
  final Map<String, _LocalTrackSyncCandidate> byWorkKey = {};

  List<_LocalTrackSyncCandidate> findMatches(
    CrossPlatformTrackIdentity identity,
  ) {
    final exact = bySyncKey[identity.syncKey];
    if (exact != null && exact.isNotEmpty) return exact;
    final stemMatches = byStemKey[identity.stemSyncKey];
    if (stemMatches != null && stemMatches.length == 1) return stemMatches;
    return const <_LocalTrackSyncCandidate>[];
  }

  _LocalTrackSyncCandidate? firstForWorkKey(String workKey) =>
      byWorkKey[workKey];
}

_LocalTrackIdentityIndex _loadLocalTrackIdentityIndexSync(
  SyncSqliteDatabase db,
  Map<String, String>? rjByTargetKey, {
  List<String>? paths,
  Set<String>? matchingWorks,
  bool onlyWithSyncState = false,
}) {
  final where = switch (paths) {
    final paths? => 'WHERE t.path IN (${_sqlPlaceholders(paths.length)})',
    null when onlyWithSyncState =>
      '''
      WHERE p.last_played_position_ms > 0 OR p.last_played_at_ms > 0
        OR p.favorite_updated_at_ms > 0 OR p.progress_updated_at_ms > 0 OR p.is_favorite != 0
    ''',
    null => '',
  };
  final tracksWithPlayback = onlyWithSyncState
      ? 'track_playback_state p JOIN tracks t ON p.track_id = t.id'
      : 'tracks t LEFT JOIN track_playback_state p ON p.track_id = t.id';
  final rows = db.select('''
    SELECT
      t.id AS track_id,
      t.path,
      t.display_name,
      t.group_key,
      t.group_title,
      t.group_subtitle,
      t.is_single,
      p.last_played_position_ms,
      p.last_played_at_ms,
      p.is_favorite,
      p.favorite_updated_at_ms,
      p.progress_updated_at_ms,
      r.remote_metadata_kind,
      r.remote_metadata_json
    FROM $tracksWithPlayback
    LEFT JOIN track_remote_metadata r ON r.track_id = t.id
    $where
    ${onlyWithSyncState ? '' : 'ORDER BY t.id'}
  ''', paths);
  final targetRj =
      rjByTargetKey ??
      _loadTargetRjMapSync(
        db,
        targets: {
          for (final row in rows) ...[
            row['path'] as String,
            row['group_key'] as String,
          ],
        },
      );
  return _indexLocalSyncTracks((
    rows: rows,
    targetRj: targetRj,
    matchingWorks: matchingWorks,
  ));
}

Future<_LocalTrackIdentityIndex> _loadLocalTrackIdentityIndex(
  DatabaseExecutor db,
  Map<String, String>? rjByTargetKey, {
  List<String>? paths,
  Set<String>? matchingWorks,
  bool onlyWithSyncState = false,
}) async {
  final where = switch (paths) {
    final paths? =>
      'WHERE t.path IN (${List.filled(paths.length, '?').join(', ')})',
    null when onlyWithSyncState =>
      '''
      WHERE p.last_played_position_ms > 0 OR p.last_played_at_ms > 0
        OR p.favorite_updated_at_ms > 0 OR p.progress_updated_at_ms > 0 OR p.is_favorite != 0
    ''',
    null => '',
  };
  final tracksWithPlayback = onlyWithSyncState
      ? 'track_playback_state p JOIN tracks t ON p.track_id = t.id'
      : 'tracks t LEFT JOIN track_playback_state p ON p.track_id = t.id';
  final rows = await db.rawQuery('''
    SELECT
      t.id AS track_id,
      t.path,
      t.display_name,
      t.group_key,
      t.group_title,
      t.group_subtitle,
      t.is_single,
      p.last_played_position_ms,
      p.last_played_at_ms,
      p.is_favorite,
      p.favorite_updated_at_ms,
      p.progress_updated_at_ms,
      r.remote_metadata_kind,
      r.remote_metadata_json
    FROM $tracksWithPlayback
    LEFT JOIN track_remote_metadata r ON r.track_id = t.id
    $where
    ${onlyWithSyncState ? '' : 'ORDER BY t.id'}
  ''', paths);
  final targetRj =
      rjByTargetKey ??
      await _loadTargetRjMap(
        db,
        targets: {
          for (final row in rows) ...[
            row['path'] as String,
            row['group_key'] as String,
          ],
        },
      );

  final input = (rows: rows, targetRj: targetRj, matchingWorks: matchingWorks);
  if (rows.length >= 256) {
    return compute(
      _indexLocalSyncTracks,
      input,
      debugLabel: 'index_sync_tracks',
    );
  }
  return _indexLocalSyncTracks(input);
}

_LocalTrackIdentityIndex _indexLocalSyncTracks(
  ({
    List<Map<String, Object?>> rows,
    Map<String, String> targetRj,
    Set<String>? matchingWorks,
  })
  input,
) {
  final (:rows, :targetRj, :matchingWorks) = input;
  final candidates = <_LocalTrackSyncCandidate>[];
  for (final row in rows) {
    final path = row['path'] as String;
    final groupKey = row['group_key'] as String? ?? '';
    final isSingle = ((row['is_single'] as num?)?.toInt() ?? 0) != 0;
    final rjOverride =
        targetRj[PathMatcher.equivalenceKey(isSingle ? path : groupKey)] ??
        targetRj[PathMatcher.equivalenceKey(path)];
    final remoteMetadata = _decodeJsonMap(row['remote_metadata_json']);
    final workKey = CrossPlatformMediaIdentity.resolveWorkKey(
      rjCode: rjOverride,
      remoteMetadataKind: row['remote_metadata_kind'] as String?,
      isSingle: isSingle,
      remoteMetadata: remoteMetadata,
      groupSubtitle: row['group_subtitle'] as String?,
      groupTitle: row['group_title'] as String?,
      groupKey: groupKey,
      trackPath: path,
    );
    if (workKey.isEmpty ||
        (matchingWorks != null && !matchingWorks.contains(workKey))) {
      continue;
    }
    final rel = CrossPlatformMediaIdentity.resolveRelativeTrackPath(
      trackPath: path,
      groupKey: groupKey,
      isSingle: isSingle,
      remoteMetadata: remoteMetadata,
    );
    if (rel.isEmpty) continue;
    final identity = CrossPlatformTrackIdentity(
      workKey: workKey,
      relativePath: rel,
      stemPath: CrossPlatformMediaIdentity.stripExtensionPosix(rel),
    );
    candidates.add(
      _LocalTrackSyncCandidate(
        trackId: (row['track_id'] as num).toInt(),
        path: path,
        displayName: row['display_name'] as String? ?? '',
        groupKey: groupKey,
        identity: identity,
        positionMs: (row['last_played_position_ms'] as num?)?.toInt() ?? 0,
        lastPlayedAtMs: (row['last_played_at_ms'] as num?)?.toInt(),
        progressUpdatedAtMs: row['progress_updated_at_ms'] as int?,
        isFavorite: ((row['is_favorite'] as num?)?.toInt() ?? 0) != 0,
        favoriteUpdatedAtMs:
            (row['favorite_updated_at_ms'] as num?)?.toInt() ?? 0,
      ),
    );
  }
  return _LocalTrackIdentityIndex(candidates);
}

Future<Map<String, CrossPlatformTrackIdentity>> _loadSyncLabelTrackIdentities(
  DatabaseExecutor txn,
  Map<String, String> rjByTargetKey,
  Set<String> labelPaths,
) async {
  if (labelPaths.isEmpty) return const {};
  // Older labels may point at an equivalent SAF URI or Windows path for a
  // track that has never been played. Match paths before loading metadata.
  final rows = await txn.query('tracks', columns: ['path'], orderBy: 'rowid');
  final input = (rows, labelPaths);
  final paths = rows.length >= 256
      ? await compute(_syncLabelPaths, input, debugLabel: 'match_sync_labels')
      : _syncLabelPaths(input);
  final identities = <String, CrossPlatformTrackIdentity>{};
  for (final chunk in _stringChunks(paths)) {
    final index = await _loadLocalTrackIdentityIndex(
      txn,
      rjByTargetKey,
      paths: chunk,
    );
    identities.addAll(index.byNormalizedPath);
  }
  return identities;
}

List<String> _syncLabelPaths((List<Map<String, Object?>>, Set<String>) input) {
  final (rows, labelPaths) = input;
  return [
    for (final row in rows)
      if (row['path'] case final String path
          when labelPaths.contains(PathMatcher.equivalenceKey(path)))
        path,
  ];
}

CrossPlatformTrackIdentity? _resolveIdentityForLabelTrackKey(
  String trackKey, [
  Map<String, CrossPlatformTrackIdentity>? localIdentities,
]) {
  final direct = localIdentities?[PathMatcher.equivalenceKey(trackKey)];
  if (direct != null) return direct;
  if (trackKey.startsWith('asmr.one:')) {
    final rest = trackKey.substring('asmr.one:'.length);
    final sep = rest.indexOf(':');
    if (sep > 0 && sep + 1 < rest.length) {
      final sourceId = rest.substring(0, sep);
      final rel = rest.substring(sep + 1);
      final rj = CrossPlatformMediaIdentity.normalizeRjCode(sourceId);
      return CrossPlatformMediaIdentity.fromWorkAndRelativePath(
        workKey: rj != null ? 'rj:$rj' : 'asmr-key:$sourceId',
        relativePath: rel,
      );
    }
  }
  final doubleColon = trackKey.indexOf('::');
  if (doubleColon > 0 &&
      (trackKey.startsWith('rj:') ||
          trackKey.startsWith('asmr:') ||
          trackKey.startsWith('asmr-key:') ||
          trackKey.startsWith('work:'))) {
    return CrossPlatformMediaIdentity.fromWorkAndRelativePath(
      workKey: trackKey.substring(0, doubleColon),
      relativePath: trackKey.substring(doubleColon + 2),
    );
  }
  final rjInKey = CrossPlatformMediaIdentity.normalizeRjCode(trackKey);
  if (rjInKey != null) {
    final normalized = trackKey.replaceAll('\\', '/');
    final rjMatch = RegExp(
      r'RJ\d{6,}',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (rjMatch != null) {
      final slashAfterWork = normalized.indexOf('/', rjMatch.end);
      if (slashAfterWork >= 0 && slashAfterWork + 1 < normalized.length) {
        return CrossPlatformMediaIdentity.fromWorkAndRelativePath(
          workKey: 'rj:$rjInKey',
          relativePath: normalized.substring(slashAfterWork + 1),
        );
      }
    }
  }
  return null;
}

Future<Map<String, Map<String, int>>> _snapshotDayLedgerInTxn(
  Transaction txn,
  String localDeviceId,
) async {
  final totalRows = await txn.query('listening_days');
  final ledgerRows = await txn.query('sync_listening_day_ledger');
  final byDevice = <String, Map<String, int>>{};
  final peerSumByDate = <String, int>{};
  final writer = _SyncWriteBatch(txn);

  for (final row in ledgerRows) {
    if (writer.checkpoint() case final pause?) await pause;
    final dev = row['device_id'] as String;
    final date = row['date'] as String;
    final ms = (row['milliseconds'] as num).toInt();
    byDevice.putIfAbsent(dev, () => <String, int>{})[date] = ms;
    if (dev != localDeviceId) {
      peerSumByDate[date] = (peerSumByDate[date] ?? 0) + ms;
    }
  }

  final ownMap = byDevice.putIfAbsent(localDeviceId, () => <String, int>{});
  for (final row in totalRows) {
    if (writer.checkpoint() case final pause?) await pause;
    final date = row['date'] as String;
    final totalMs = (row['milliseconds'] as num).toInt();
    final ownMs = totalMs - (peerSumByDate[date] ?? 0);
    final prevOwn = ownMap[date] ?? 0;
    if (ownMs > prevOwn) {
      ownMap[date] = ownMs;
      writer.batch.insert('sync_listening_day_ledger', <String, Object?>{
        'device_id': localDeviceId,
        'date': date,
        'milliseconds': ownMs,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }
  await writer.flush();
  return byDevice;
}

Future<Map<String, Map<String, Map<String, int>>>> _snapshotWorkDayLedgerInTxn(
  Transaction txn,
  String localDeviceId,
) async {
  final totalRows = await txn.query('listening_work_days');
  final ledgerRows = await txn.query('sync_listening_work_ledger');
  final byDevice = <String, Map<String, Map<String, int>>>{};
  final peerSumByDateWork = <String, Map<String, int>>{};
  final writer = _SyncWriteBatch(txn);

  for (final row in ledgerRows) {
    if (writer.checkpoint() case final pause?) await pause;
    final dev = row['device_id'] as String;
    final date = row['date'] as String;
    final wk = row['work_key'] as String;
    final ms = (row['milliseconds'] as num).toInt();
    byDevice
            .putIfAbsent(dev, () => <String, Map<String, int>>{})
            .putIfAbsent(date, () => <String, int>{})[wk] =
        ms;
    if (dev != localDeviceId) {
      final dateMap = peerSumByDateWork.putIfAbsent(
        date,
        () => <String, int>{},
      );
      dateMap[wk] = (dateMap[wk] ?? 0) + ms;
    }
  }

  final ownDates = byDevice.putIfAbsent(
    localDeviceId,
    () => <String, Map<String, int>>{},
  );
  for (final row in totalRows) {
    if (writer.checkpoint() case final pause?) await pause;
    final date = row['date'] as String;
    final wk = row['work_key'] as String;
    // Only sync portable work keys (rj:* or asmr:*); skip platform-local paths.
    if (!wk.startsWith('rj:') && !wk.startsWith('asmr:')) continue;
    final totalMs = (row['milliseconds'] as num).toInt();
    final peerMs = peerSumByDateWork[date]?[wk] ?? 0;
    final ownMs = totalMs - peerMs;
    final ownWorks = ownDates.putIfAbsent(date, () => <String, int>{});
    final prevOwn = ownWorks[wk] ?? 0;
    if (ownMs > prevOwn) {
      ownWorks[wk] = ownMs;
      writer.batch.insert('sync_listening_work_ledger', <String, Object?>{
        'device_id': localDeviceId,
        'date': date,
        'work_key': wk,
        'milliseconds': ownMs,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }
  await writer.flush();
  return byDevice;
}

PersistedSyncTrackRow _syncTrackRowFromDb(Map<String, Object?> row) =>
    PersistedSyncTrackRow(
      syncKey: row['sync_key'] as String,
      workKey: row['work_key'] as String,
      relativePath: row['relative_path'] as String,
      stemKey: row['stem_key'] as String,
      positionMs: (row['position_ms'] as num?)?.toInt() ?? 0,
      lastPlayedAtMs: (row['last_played_at_ms'] as num?)?.toInt(),
      progressUpdatedAtMs: row['progress_updated_at_ms'] as int?,
      isFavorite: ((row['is_favorite'] as num?)?.toInt() ?? 0) != 0,
      favoriteUpdatedAtMs:
          (row['favorite_updated_at_ms'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
    );

Map<String, Object?> _syncTrackRowToDb(PersistedSyncTrackRow row) =>
    <String, Object?>{
      'sync_key': row.syncKey,
      'work_key': row.workKey,
      'relative_path': row.relativePath,
      'stem_key': row.stemKey,
      'position_ms': row.positionMs,
      'progress_updated_at_ms': row.progressUpdatedAtMs,
      'last_played_at_ms': row.lastPlayedAtMs,
      'is_favorite': row.isFavorite ? 1 : 0,
      'favorite_updated_at_ms': row.favoriteUpdatedAtMs,
      'updated_at_ms': row.updatedAtMs,
    };

PersistedSyncWorkRow _syncWorkRowFromDb(Map<String, Object?> row) {
  List<String> decodeList(Object? raw) {
    if (raw is! String || raw.isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      }
    } on Object {
      // Ignore malformed legacy list JSON.
    }
    return const <String>[];
  }

  return PersistedSyncWorkRow(
    workKey: row['work_key'] as String,
    rjCode: row['rj_code'] as String? ?? '',
    workTitle: row['work_title'] as String? ?? '',
    circleName: row['circle_name'] as String? ?? '',
    voiceActors: decodeList(row['voice_actors_json']),
    tags: decodeList(row['tags_json']),
    releaseDateMs: (row['release_date_ms'] as num?)?.toInt(),
    salesCount: (row['sales_count'] as num?)?.toInt(),
    rating: (row['rating'] as num?)?.toDouble(),
    detailUpdatedAtMs: (row['detail_updated_at_ms'] as num?)?.toInt() ?? 0,
    listenStatus: row['listen_status'] as String?,
    userRating: (row['user_rating'] as num?)?.toInt(),
    reviewText: row['review_text'] as String? ?? '',
    reviewUpdatedAtMs: (row['review_updated_at_ms'] as num?)?.toInt() ?? 0,
  );
}

Map<String, Object?> _syncWorkRowToDb(PersistedSyncWorkRow row) =>
    <String, Object?>{
      'work_key': row.workKey,
      'rj_code': row.rjCode,
      'work_title': row.workTitle,
      'circle_name': row.circleName,
      'voice_actors_json': jsonEncode(row.voiceActors),
      'tags_json': jsonEncode(row.tags),
      'release_date_ms': row.releaseDateMs,
      'sales_count': row.salesCount,
      'rating': row.rating,
      'detail_updated_at_ms': row.detailUpdatedAtMs,
      'listen_status': row.listenStatus,
      'user_rating': row.userRating,
      'review_text': row.reviewText,
      'review_updated_at_ms': row.reviewUpdatedAtMs,
    };

PersistedSyncWorkRow _mergeSyncWorkRows(
  PersistedSyncWorkRow current,
  PersistedSyncWorkRow incoming,
) {
  final takeDetail = incoming.detailUpdatedAtMs > current.detailUpdatedAtMs;
  final takeReview = incoming.reviewUpdatedAtMs > current.reviewUpdatedAtMs;
  return PersistedSyncWorkRow(
    workKey: current.workKey,
    rjCode: incoming.rjCode.isNotEmpty ? incoming.rjCode : current.rjCode,
    workTitle: takeDetail ? incoming.workTitle : current.workTitle,
    circleName: takeDetail ? incoming.circleName : current.circleName,
    voiceActors: takeDetail ? incoming.voiceActors : current.voiceActors,
    tags: takeDetail ? incoming.tags : current.tags,
    releaseDateMs: takeDetail ? incoming.releaseDateMs : current.releaseDateMs,
    salesCount: takeDetail ? incoming.salesCount : current.salesCount,
    rating: takeDetail ? incoming.rating : current.rating,
    detailUpdatedAtMs: takeDetail
        ? incoming.detailUpdatedAtMs
        : current.detailUpdatedAtMs,
    listenStatus: takeReview ? incoming.listenStatus : current.listenStatus,
    userRating: takeReview ? incoming.userRating : current.userRating,
    reviewText: takeReview ? incoming.reviewText : current.reviewText,
    reviewUpdatedAtMs: takeReview
        ? incoming.reviewUpdatedAtMs
        : current.reviewUpdatedAtMs,
  );
}

Future<Map<String, PersistedSyncWorkRow>> _collectSyncWorkStatesInTxn(
  DatabaseExecutor txn, {
  List<(String, String)>? rjDetailTargets,
}) async {
  final map = <String, PersistedSyncWorkRow>{};
  final storedRows = await txn.query('sync_work_states');
  for (final row in storedRows) {
    final parsed = _syncWorkRowFromDb(row);
    map[parsed.workKey] = parsed;
  }

  final List<(String, String)> targets;
  if (rjDetailTargets != null) {
    targets = rjDetailTargets;
  } else {
    final detailTargetRows = await txn.query(
      'audio_details',
      columns: const ['target_type', 'target_path', 'rj_code'],
      where: "rj_code != ''",
    );
    targets = <(String, String)>[
      for (final r in detailTargetRows)
        (r['target_type'] as String, r['target_path'] as String),
    ];
  }
  if (targets.isEmpty) return map;

  final records = await _loadAudioDetailRecords(txn, targets);
  for (final rec in records) {
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(rec.rjCode);
    if (rj == null) continue;
    final workKey = 'rj:$rj';
    final hasMetadata =
        rec.workTitle.trim().isNotEmpty ||
        rec.circleName.trim().isNotEmpty ||
        rec.voiceActors.isNotEmpty ||
        rec.tags.isNotEmpty ||
        rec.releaseDate != null ||
        rec.salesCount != null ||
        rec.rating != null;
    final detailTs = hasMetadata
        ? (rec.updatedAt?.millisecondsSinceEpoch ??
              rec.createdAt?.millisecondsSinceEpoch ??
              1)
        : 0;
    final reviewTs = rec.reviewUpdatedAt?.millisecondsSinceEpoch ?? 0;
    if (detailTs <= 0 && reviewTs <= 0) continue;

    final candidate = PersistedSyncWorkRow(
      workKey: workKey,
      rjCode: rj,
      workTitle: rec.workTitle,
      circleName: rec.circleName,
      voiceActors: rec.voiceActors,
      tags: rec.tags,
      releaseDateMs: rec.releaseDate?.millisecondsSinceEpoch,
      salesCount: rec.salesCount,
      rating: rec.rating,
      detailUpdatedAtMs: detailTs,
      listenStatus: rec.listenStatus,
      userRating: rec.userRating,
      reviewText: rec.reviewText,
      reviewUpdatedAtMs: reviewTs,
    );
    final existing = map[workKey];
    map[workKey] = existing == null
        ? candidate
        : _mergeSyncWorkRows(existing, candidate);
  }
  return map;
}

Future<({Set<(String, String)> updatedDetailTargets, int mergedCount})>
_mergeIncomingWorkStatesInTxn(
  DatabaseExecutor txn,
  _SyncWriteBatch writer,
  List<PersistedSyncWorkRow> incomingList,
) async {
  final incomingWorkKeys = <String>{};
  final incomingRjCodes = <String>{};
  for (final item in incomingList) {
    if (writer.checkpoint() case final pause?) await pause;
    final rj =
        CrossPlatformMediaIdentity.normalizeRjCode(item.rjCode) ??
        CrossPlatformMediaIdentity.normalizeRjCode(item.workKey);
    final workKey = rj != null ? 'rj:$rj' : item.workKey.trim();
    if (workKey.isNotEmpty) incomingWorkKeys.add(workKey);
    if (rj != null) incomingRjCodes.add(rj);
  }
  if (incomingWorkKeys.isEmpty) {
    return (updatedDetailTargets: const <(String, String)>{}, mergedCount: 0);
  }

  final existingRows = await _queryWhereIn(
    txn,
    'sync_work_states',
    'work_key',
    incomingWorkKeys,
  );
  final existingByKey = <String, PersistedSyncWorkRow>{};
  for (final row in existingRows) {
    if (writer.checkpoint() case final pause?) await pause;
    existingByKey[row['work_key'] as String] = _syncWorkRowFromDb(row);
  }

  final targetsByRj = <String, List<(String, String)>>{};
  final matchedTargets = <(String, String)>{};
  if (incomingRjCodes.isNotEmpty) {
    for (final chunk in _stringChunks(incomingRjCodes)) {
      final detailTargetRows = await txn.query(
        'audio_details',
        columns: const ['target_type', 'target_path', 'rj_code'],
        where:
            "rj_code != '' AND rj_code COLLATE NOCASE IN (${_sqlPlaceholders(chunk.length)})",
        whereArgs: chunk,
      );
      for (final r in detailTargetRows) {
        if (writer.checkpoint() case final pause?) await pause;
        final rj = CrossPlatformMediaIdentity.normalizeRjCode(
          r['rj_code'] as String?,
        );
        if (rj == null || !incomingRjCodes.contains(rj)) continue;
        final target = (r['target_type'] as String, r['target_path'] as String);
        targetsByRj.putIfAbsent(rj, () => <(String, String)>[]).add(target);
        matchedTargets.add(target);
      }
    }
  }
  final localRecords = matchedTargets.isEmpty
      ? const <AudioDetailRecord>[]
      : await _loadAudioDetailRecords(txn, matchedTargets);
  final localByTarget = <(String, String), AudioDetailRecord>{
    for (final rec in localRecords) (rec.targetType, rec.targetPath): rec,
  };

  final updatedDetailTargets = <(String, String)>{};
  var mergedCount = 0;

  for (final incoming in incomingList) {
    if (writer.checkpoint() case final pause?) await pause;
    final rj =
        CrossPlatformMediaIdentity.normalizeRjCode(incoming.rjCode) ??
        CrossPlatformMediaIdentity.normalizeRjCode(incoming.workKey);
    final workKey = rj != null ? 'rj:$rj' : incoming.workKey.trim();
    if (workKey.isEmpty) continue;

    final normalizedIncoming = PersistedSyncWorkRow(
      workKey: workKey,
      rjCode: rj ?? incoming.rjCode,
      workTitle: incoming.workTitle,
      circleName: incoming.circleName,
      voiceActors: incoming.voiceActors,
      tags: incoming.tags,
      releaseDateMs: incoming.releaseDateMs,
      salesCount: incoming.salesCount,
      rating: incoming.rating,
      detailUpdatedAtMs: incoming.detailUpdatedAtMs,
      listenStatus: incoming.listenStatus,
      userRating: incoming.userRating,
      reviewText: incoming.reviewText,
      reviewUpdatedAtMs: incoming.reviewUpdatedAtMs,
    );

    final prev = existingByKey[workKey];
    final newerInTable =
        prev == null ||
        normalizedIncoming.detailUpdatedAtMs > prev.detailUpdatedAtMs ||
        normalizedIncoming.reviewUpdatedAtMs > prev.reviewUpdatedAtMs;
    if (newerInTable) {
      final merged = prev == null
          ? normalizedIncoming
          : _mergeSyncWorkRows(prev, normalizedIncoming);
      existingByKey[workKey] = merged;
      writer.batch.insert(
        'sync_work_states',
        _syncWorkRowToDb(merged),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      mergedCount++;
    }

    if (rj == null) continue;
    final targets = targetsByRj[rj];
    if (targets == null) continue;
    for (final target in targets) {
      if (writer.checkpoint() case final pause?) await pause;
      final local = localByTarget[target];
      if (local == null) continue;
      final localDetailTs =
          local.updatedAt?.millisecondsSinceEpoch ??
          local.createdAt?.millisecondsSinceEpoch ??
          0;
      final localReviewTs = local.reviewUpdatedAt?.millisecondsSinceEpoch ?? 0;
      final applyDetail = normalizedIncoming.detailUpdatedAtMs > localDetailTs;
      final applyReview = normalizedIncoming.reviewUpdatedAtMs > localReviewTs;
      if (!applyDetail && !applyReview) continue;

      final nextRecord = AudioDetailRecord(
        targetType: local.targetType,
        targetPath: local.targetPath,
        rjCode: local.rjCode,
        workTitle: applyDetail && normalizedIncoming.workTitle.isNotEmpty
            ? normalizedIncoming.workTitle
            : local.workTitle,
        circleName: applyDetail && normalizedIncoming.circleName.isNotEmpty
            ? normalizedIncoming.circleName
            : local.circleName,
        voiceActors: applyDetail && normalizedIncoming.voiceActors.isNotEmpty
            ? normalizedIncoming.voiceActors
            : local.voiceActors,
        tags: applyDetail && normalizedIncoming.tags.isNotEmpty
            ? normalizedIncoming.tags
            : local.tags,
        cardCoverPath: local.cardCoverPath,
        cardCoverSelected: local.cardCoverSelected,
        releaseDate: applyDetail && normalizedIncoming.releaseDateMs != null
            ? DateTime.fromMillisecondsSinceEpoch(
                normalizedIncoming.releaseDateMs!,
              )
            : local.releaseDate,
        duration: local.duration,
        salesCount: applyDetail
            ? (normalizedIncoming.salesCount ?? local.salesCount)
            : local.salesCount,
        rating: applyDetail
            ? (normalizedIncoming.rating ?? local.rating)
            : local.rating,
        listenStatus: applyReview
            ? normalizedIncoming.listenStatus
            : local.listenStatus,
        userRating: applyReview
            ? normalizedIncoming.userRating
            : local.userRating,
        reviewText: applyReview
            ? normalizedIncoming.reviewText
            : local.reviewText,
        reviewUpdatedAt: applyReview
            ? DateTime.fromMillisecondsSinceEpoch(
                normalizedIncoming.reviewUpdatedAtMs,
              )
            : local.reviewUpdatedAt,
        createdAt: local.createdAt,
        updatedAt: applyDetail
            ? DateTime.fromMillisecondsSinceEpoch(
                normalizedIncoming.detailUpdatedAtMs,
              )
            : local.updatedAt,
      );
      localByTarget[target] = nextRecord;
      _writeAudioDetailRecordToBatch(writer.batch, nextRecord);
      updatedDetailTargets.add(target);
    }
  }

  return (updatedDetailTargets: updatedDetailTargets, mergedCount: mergedCount);
}
