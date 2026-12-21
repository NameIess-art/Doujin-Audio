part of 'app_database.dart';

const _asmrAccountHistoryPrefix = 'asmr_account_history:';
const _asmrAccountHistoryLimit = 60;

List<int> _decodeAsmrAccountHistory(String? value) {
  if (value == null) return const [];
  final decoded = jsonDecode(value);
  return decoded is List
      ? decoded.whereType<int>().take(_asmrAccountHistoryLimit).toList()
      : const [];
}

extension AppDatabaseAsmr on AppDatabase {
  // ---- ASMR.ONE app data ----

  Future<List<String>> loadAsmrVisibleCategoryNames() async {
    return _runDatabaseRead((db) async {
      final rows = await db.query(
        'asmr_visible_categories',
        orderBy: 'sort_order ASC',
      );
      return rows
          .map((row) => row['category'] as String?)
          .whereType<String>()
          .toList(growable: false);
    });
  }

  Future<void> saveAsmrVisibleCategoryNames(List<String> categories) async {
    await _runDatabaseWrite((db) async {
      final batch = db.batch();
      batch.delete('asmr_visible_categories');
      for (var i = 0; i < categories.length; i++) {
        batch.insert('asmr_visible_categories', {
          'category': categories[i],
          'sort_order': i,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<String?> loadAppSetting(String key) async {
    return _runDatabaseRead((db) async {
      final rows = await db.query(
        'app_kv_settings',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [key],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return rows.first['value'] as String?;
    });
  }

  Future<Map<String, String?>> loadAppSettings(List<String> keys) async {
    if (keys.isEmpty) return const {};
    return _runDatabaseRead((db) async {
      final rows = await _queryWhereIn(
        db,
        'app_kv_settings',
        'key',
        keys.toSet(),
        columns: const ['key', 'value'],
      );
      return {
        for (final row in rows) row['key'] as String: row['value'] as String?,
      };
    });
  }

  Future<void> saveAppSetting(String key, String? value) async {
    await _runDatabaseWrite((db) async {
      if (value == null) {
        await db.delete('app_kv_settings', where: 'key = ?', whereArgs: [key]);
        return;
      }
      await db.insert('app_kv_settings', {
        'key': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> saveAppSettings(Map<String, String> values) async {
    if (values.isEmpty) return;
    await _runDatabaseWrite((db) async {
      final batch = db.batch();
      for (final entry in values.entries) {
        batch.insert('app_kv_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<AsmrWorkRecord>> loadAsmrWorkList(String listType) {
    return _runDatabaseReadSync(
      (db) => _loadAsmrWorkListRecordsSync(db, listType),
    );
  }

  /// Queries an ASMR work list and maps each record inside the read-only WAL
  /// worker isolate in a single IPC round-trip (eliminating UI-isolate JSON
  /// decoding and `compute()` double-copy). [mapper] must be a sendable
  /// top-level or static function.
  Future<List<T>> loadAsmrWorkListMapped<T>(
    String listType,
    T Function(AsmrWorkRecord record) mapper,
  ) {
    return _runDatabaseReadSync((db) {
      final records = _loadAsmrWorkListRecordsSync(db, listType);
      return [for (final record in records) mapper(record)];
    });
  }

  Future<void> saveAsmrWorkList(
    String listType,
    List<AsmrWorkRecord> works,
  ) async {
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final batch = txn.batch();
        _replaceAsmrWorkListInBatch(batch, listType, works);
        _deleteUnreferencedAsmrWorksInBatch(batch);
        await batch.commit(noResult: true);
      });
    });
  }

  Future<List<AsmrSyncOperationRecord>> loadAsmrSyncOperations({
    String? accountKey,
  }) async {
    return _runDatabaseRead((db) async {
      final rows = await db.query(
        'asmr_sync_operations',
        where: accountKey == null ? null : 'account_key = ?',
        whereArgs: accountKey == null ? null : [accountKey],
        orderBy: 'sort_order ASC, id ASC',
      );
      return rows
          .map(
            (row) => AsmrSyncOperationRecord(
              type: row['type'] as String? ?? '',
              workId: (row['work_id'] as num?)?.toInt() ?? 0,
              sourceId: row['source_id'] as String? ?? '',
              createdAt:
                  _dateTimeFromMs(row['created_at_ms']) ??
                  DateTime.fromMillisecondsSinceEpoch(0),
              retryCount: (row['retry_count'] as num?)?.toInt() ?? 0,
              progress: row['progress'] as String?,
              userRating: (row['user_rating'] as num?)?.toInt(),
              reviewText: row['review_text'] as String?,
              hasReviewPayload:
                  ((row['has_review_payload'] as num?)?.toInt() ?? 0) == 1,
            ),
          )
          .where((operation) => operation.workId > 0)
          .toList(growable: false);
    });
  }

  Future<void> saveAsmrSyncOperations(
    List<AsmrSyncOperationRecord> operations, {
    String accountKey = '',
  }) async {
    await _runDatabaseWrite((db) async {
      final batch = db.batch();
      _replaceAsmrSyncOperationsInBatch(batch, operations, accountKey);
      await batch.commit(noResult: true);
    });
  }

  Future<void> saveAsmrAccountSyncState(
    List<AsmrWorkRecord> favoriteWorks,
    List<AsmrWorkRecord> historyWorks,
    List<AsmrSyncOperationRecord> operations, {
    List<AsmrWorkRecord> reviewedWorks = const <AsmrWorkRecord>[],
    String accountKey = '',
  }) async {
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final batch = txn.batch();
        final historyById = <String, AsmrWorkRecord>{
          for (final work in historyWorks) work.workKey: work,
        };
        final reviewedById = <String, AsmrWorkRecord>{
          for (final work in reviewedWorks) work.workKey: work,
        };
        final favoriteById = <String, AsmrWorkRecord>{
          for (final work in favoriteWorks) work.workKey: work,
        };
        final workById = <String, AsmrWorkRecord>{
          ...historyById,
          ...reviewedById,
          ...favoriteById,
        };
        final rows = await _queryWhereIn(
          txn,
          'asmr_works',
          'work_key',
          workById.keys,
        );
        final rowsById = {
          for (final row in rows) row['work_key'] as String: row,
        };
        final retainedIds = workById.keys.where(rowsById.containsKey).toList();
        final voiceActorsById = await _loadAsmrWorkTextValues(
          txn,
          table: 'asmr_work_voice_actors',
          idColumn: 'work_id',
          valueColumn: 'name',
          ids: retainedIds,
        );
        final tagsById = await _loadAsmrWorkTextValues(
          txn,
          table: 'asmr_work_tags',
          idColumn: 'work_id',
          valueColumn: 'tag',
          ids: retainedIds,
        );
        for (final work in workById.values) {
          _writeAsmrWorkToBatch(
            batch,
            work,
            isFavorite: favoriteById.containsKey(work.workKey),
            existingRow: rowsById[work.workKey],
            existingVoiceActors: voiceActorsById[work.workKey] ?? const [],
            existingTags: tagsById[work.workKey] ?? const [],
          );
        }
        final existingLists = <String, List<String>>{};
        for (final row in await txn.query(
          'asmr_work_lists',
          columns: ['list_type', 'work_id'],
          orderBy: 'list_type, sort_order',
        )) {
          existingLists
              .putIfAbsent(row['list_type'] as String, () => [])
              .add(row['work_id'] as String);
        }
        var membershipChanged = false;
        for (final (type, works) in [
          ('favorites', favoriteById),
          ('reviewed', reviewedById),
          ('history', historyById),
        ]) {
          final workIds = works.keys.toList(growable: false);
          if (listEquals(existingLists[type] ?? const [], workIds)) continue;
          membershipChanged = true;
          _replaceAsmrWorkListMembershipInBatch(batch, type, workIds);
        }
        if (membershipChanged) _deleteUnreferencedAsmrWorksInBatch(batch);
        final storedOperations = await txn.query(
          'asmr_sync_operations',
          where: 'account_key = ?',
          whereArgs: [accountKey],
          orderBy: 'sort_order, id',
        );
        var operationsChanged = storedOperations.length != operations.length;
        for (
          var index = 0;
          !operationsChanged && index < operations.length;
          index++
        ) {
          final expected = _asmrSyncOperationToRow(
            operations[index],
            index,
            accountKey,
          );
          final stored = storedOperations[index];
          operationsChanged = expected.entries.any(
            (entry) => stored[entry.key] != entry.value,
          );
        }
        if (operationsChanged) {
          _replaceAsmrSyncOperationsInBatch(batch, operations, accountKey);
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<void> saveAsmrHistoryState(
    AsmrWorkRecord work,
    List<String> historyWorkIds,
    AsmrSyncOperationRecord? operation, {
    String accountKey = '',
  }) async {
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final previousHistory = await txn.query(
          'asmr_work_lists',
          columns: ['work_id', 'sort_order'],
          where: 'list_type = ?',
          whereArgs: ['history'],
          orderBy: 'sort_order ASC',
        );
        final authoritative = await txn.rawQuery(
          'SELECT w.resources_json FROM asmr_works w '
          'INNER JOIN asmr_work_lists l ON l.work_id = w.work_key '
          'WHERE l.list_type IN (?, ?) AND l.work_id = ? LIMIT 1',
          ['favorites', 'reviewed', work.workKey],
        );
        final batch = txn.batch();
        // Favorites and reviewed rows own shared work/review metadata.
        if (authoritative.isEmpty) {
          _writeAsmrWorkToBatch(batch, work, isFavorite: false);
        } else if (authoritative.single['resources_json'] !=
            work.resourcesJson) {
          batch.update(
            'asmr_works',
            {'resources_json': work.resourcesJson},
            where: 'work_key = ?',
            whereArgs: [work.workKey],
          );
        }
        final retainedIds = historyWorkIds.toSet();
        final previousIds = [
          for (final row in previousHistory) row['work_id'] as String,
        ];
        final removedIds = [
          for (final id in previousIds)
            if (!retainedIds.contains(id)) id,
        ];
        final canMoveToFront =
            historyWorkIds.firstOrNull == work.workKey &&
            listEquals(
              historyWorkIds.skip(1).toList(growable: false),
              previousIds
                  .where((id) => id != work.workKey && retainedIds.contains(id))
                  .toList(growable: false),
            );
        final firstOrder =
            previousHistory.firstOrNull?['sort_order'] as int? ?? 0;
        if (canMoveToFront && firstOrder > -0x7fffffffffffffff) {
          // Leave the retained rows in place when play history moves one work
          // to the front, to avoid updating every item's sort key.
          for (final chunk in _stringChunks(removedIds)) {
            final placeholders = List.filled(chunk.length, '?').join(', ');
            batch.delete(
              'asmr_work_lists',
              where: 'list_type = ? AND work_id IN ($placeholders)',
              whereArgs: ['history', ...chunk],
            );
          }
          if (previousIds.firstOrNull != work.workKey) {
            batch.insert('asmr_work_lists', {
              'list_type': 'history',
              'work_id': work.workKey,
              'sort_order': firstOrder - 1,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        } else {
          _replaceAsmrWorkListMembershipInBatch(
            batch,
            'history',
            historyWorkIds,
          );
        }
        _deleteUnreferencedAsmrWorksInBatch(batch, workIds: removedIds);
        if (operation != null) {
          if (accountKey.isNotEmpty) {
            final key = '$_asmrAccountHistoryPrefix$accountKey';
            final rows = await txn.query(
              'app_kv_settings',
              columns: ['value'],
              where: 'key = ?',
              whereArgs: [key],
              limit: 1,
            );
            final previous = _decodeAsmrAccountHistory(
              rows.firstOrNull?['value'] as String?,
            );
            if (previous.firstOrNull != operation.workId) {
              batch.insert('app_kv_settings', {
                'key': key,
                'value': jsonEncode([
                  operation.workId,
                  ...previous
                      .where((id) => id != operation.workId)
                      .take(_asmrAccountHistoryLimit - 1),
                ]),
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
          final lastOperation = await txn.query(
            'asmr_sync_operations',
            columns: ['sort_order'],
            where: 'account_key = ?',
            whereArgs: [accountKey],
            orderBy: 'sort_order DESC',
            limit: 1,
          );
          final nextOrder = lastOperation.isEmpty
              ? 0
              : (lastOperation.single['sort_order'] as int) + 1;
          batch.delete(
            'asmr_sync_operations',
            where: 'account_key = ? AND type = ? AND work_id = ?',
            whereArgs: [accountKey, operation.type, operation.workId],
          );
          _writeAsmrSyncOperationToBatch(
            batch,
            operation,
            nextOrder,
            accountKey,
          );
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<List<int>> loadAsmrAccountHistory(String accountKey) async =>
      _decodeAsmrAccountHistory(
        await loadAppSetting('$_asmrAccountHistoryPrefix$accountKey'),
      );

  Future<void> saveAsmrFavoriteState(
    List<AsmrWorkRecord> works,
    bool favorite,
    List<AsmrSyncOperationRecord> operations, {
    String accountKey = '',
  }) async {
    if (works.isEmpty) return;
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final firstFavorite = await txn.query(
          'asmr_work_lists',
          columns: ['sort_order'],
          where: 'list_type = ?',
          whereArgs: ['favorites'],
          orderBy: 'sort_order ASC',
          limit: 1,
        );
        var favoriteOrder = firstFavorite.isEmpty
            ? 0
            : firstFavorite.single['sort_order'] as int;
        final lastOperation = await txn.query(
          'asmr_sync_operations',
          columns: ['sort_order'],
          where: 'account_key = ?',
          whereArgs: [accountKey],
          orderBy: 'sort_order DESC',
          limit: 1,
        );
        var operationOrder = lastOperation.isEmpty
            ? 0
            : (lastOperation.single['sort_order'] as int) + 1;
        final firstReviewed = await txn.query(
          'asmr_work_lists',
          columns: ['sort_order'],
          where: 'list_type = ?',
          whereArgs: ['reviewed'],
          orderBy: 'sort_order ASC',
          limit: 1,
        );
        var reviewedOrder = firstReviewed.isEmpty
            ? 0
            : firstReviewed.single['sort_order'] as int;
        final batch = txn.batch();
        for (final work in works) {
          final hasReview =
              work.listenStatus != null ||
              work.userRating != null ||
              work.reviewText.trim().isNotEmpty;
          if (favorite) {
            _writeAsmrWorkToBatch(batch, work, isFavorite: true);
            // Prepending does not require rewriting every existing membership.
            batch.insert('asmr_work_lists', {
              'list_type': 'favorites',
              'work_id': work.workKey,
              'sort_order': --favoriteOrder,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            batch.insert('asmr_work_lists', {
              'list_type': 'reviewed',
              'work_id': work.workKey,
              'sort_order': --reviewedOrder,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          } else {
            batch.delete(
              'asmr_work_lists',
              where: 'list_type = ? AND work_id = ?',
              whereArgs: ['favorites', work.workKey],
            );
            if (!hasReview) {
              batch.delete(
                'asmr_work_lists',
                where: 'list_type = ? AND work_id = ?',
                whereArgs: ['reviewed', work.workKey],
              );
            }
            batch.update(
              'asmr_works',
              {
                'is_favorite': 0,
                'listen_status': work.listenStatus,
                'review_updated_at_ms':
                    work.reviewUpdatedAt?.millisecondsSinceEpoch,
              },
              where: 'work_key = ?',
              whereArgs: [work.workKey],
            );
          }
        }
        if (!favorite) {
          _deleteUnreferencedAsmrWorksInBatch(
            batch,
            workIds: works.map((work) => work.workKey).toList(growable: false),
          );
        }
        for (final operation in operations) {
          batch.delete(
            'asmr_sync_operations',
            where: 'account_key = ? AND work_id = ? AND type IN (?, ?, ?, ?)',
            whereArgs: [
              accountKey,
              operation.workId,
              'favoriteAdd',
              'favoriteRemove',
              'reviewUpsert',
              'reviewDelete',
            ],
          );
          _writeAsmrSyncOperationToBatch(
            batch,
            operation,
            operationOrder++,
            accountKey,
          );
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<void> saveAsmrReviewState(
    AsmrWorkRecord work, {
    required bool favorite,
    required bool reviewed,
    AsmrSyncOperationRecord? operation,
    String accountKey = '',
  }) async {
    await _runDatabaseWrite((db) async {
      await db.transaction((txn) async {
        final batch = txn.batch();
        if (reviewed || favorite) {
          _writeAsmrWorkToBatch(batch, work, isFavorite: favorite);
        } else {
          batch.update(
            'asmr_works',
            {
              'is_favorite': 0,
              'listen_status': null,
              'user_rating': null,
              'review_text': '',
              'review_updated_at_ms':
                  work.reviewUpdatedAt?.millisecondsSinceEpoch,
            },
            where: 'work_key = ?',
            whereArgs: [work.workKey],
          );
        }

        Future<void> upsertListMembership(String listType) async {
          final existing = await txn.query(
            'asmr_work_lists',
            columns: ['sort_order'],
            where: 'list_type = ? AND work_id = ?',
            whereArgs: [listType, work.workKey],
            limit: 1,
          );
          if (existing.isNotEmpty) return;
          final first = await txn.query(
            'asmr_work_lists',
            columns: ['sort_order'],
            where: 'list_type = ?',
            whereArgs: [listType],
            orderBy: 'sort_order ASC',
            limit: 1,
          );
          final nextOrder = first.isEmpty
              ? -1
              : (first.single['sort_order'] as int) - 1;
          batch.insert('asmr_work_lists', {
            'list_type': listType,
            'work_id': work.workKey,
            'sort_order': nextOrder,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        if (favorite) {
          await upsertListMembership('favorites');
        } else {
          batch.delete(
            'asmr_work_lists',
            where: 'list_type = ? AND work_id = ?',
            whereArgs: ['favorites', work.workKey],
          );
        }
        if (reviewed) {
          await upsertListMembership('reviewed');
        } else {
          batch.delete(
            'asmr_work_lists',
            where: 'list_type = ? AND work_id = ?',
            whereArgs: ['reviewed', work.workKey],
          );
        }
        if (!favorite && !reviewed) {
          _deleteUnreferencedAsmrWorksInBatch(batch, workIds: [work.workKey]);
        }
        if (operation != null) {
          final lastOperation = await txn.query(
            'asmr_sync_operations',
            columns: ['sort_order'],
            where: 'account_key = ?',
            whereArgs: [accountKey],
            orderBy: 'sort_order DESC',
            limit: 1,
          );
          final nextOrder = lastOperation.isEmpty
              ? 0
              : (lastOperation.single['sort_order'] as int) + 1;
          batch.delete(
            'asmr_sync_operations',
            where: 'account_key = ? AND work_id = ?',
            whereArgs: [accountKey, operation.workId],
          );
          _writeAsmrSyncOperationToBatch(
            batch,
            operation,
            nextOrder,
            accountKey,
          );
        }
        await batch.commit(noResult: true);
      });
    });
  }

  @visibleForTesting
  Future<void> clearAsmrTablesForTest() async {
    await _runDatabaseWrite((db) async {
      final batch = db.batch();
      batch.delete('asmr_sync_operations');
      batch.delete('asmr_visible_categories');
      batch.delete('asmr_work_lists');
      batch.delete('asmr_work_tags');
      batch.delete('asmr_work_voice_actors');
      batch.delete('asmr_works');
      batch.delete(
        'app_kv_settings',
        where: 'key GLOB ? OR key GLOB ?',
        whereArgs: ['$_asmrAccountHistoryPrefix*', 'asmr_last_sync_at_v1_*'],
      );
      await batch.commit(noResult: true);
    });
  }
}

List<AsmrWorkRecord> _loadAsmrWorkListRecordsSync(
  SyncSqliteDatabase db,
  String listType,
) {
  final rows = db.select(
    '''
    SELECT w.*
    FROM asmr_work_lists l
    INNER JOIN asmr_works w ON w.work_key = l.work_id
    WHERE l.list_type = ?
    ORDER BY l.sort_order ASC
  ''',
    [listType],
  );
  if (rows.isEmpty) return const <AsmrWorkRecord>[];
  final ids = rows
      .map((row) => row['work_key'] as String)
      .toList(growable: false);
  final voiceActorsById = _loadAsmrWorkTextValuesSync(
    db,
    table: 'asmr_work_voice_actors',
    idColumn: 'work_id',
    valueColumn: 'name',
    ids: ids,
  );
  final tagsById = _loadAsmrWorkTextValuesSync(
    db,
    table: 'asmr_work_tags',
    idColumn: 'work_id',
    valueColumn: 'tag',
    ids: ids,
  );
  return rows
      .map(
        (row) => _asmrWorkFromRow(
          row,
          voiceActors: voiceActorsById[row['work_key'] as String],
          tags: tagsById[row['work_key'] as String],
        ),
      )
      .toList(growable: false);
}
