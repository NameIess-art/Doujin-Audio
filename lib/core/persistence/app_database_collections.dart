part of 'app_database.dart';

const _collectionTables = ['work_collection_groups', 'work_collection_items'];
String _collectionTable(String kind) => switch (kind) {
  'group' || 'groupOrder' => _collectionTables.first,
  'item' || 'itemOrder' => _collectionTables.last,
  _ => throw const FormatException('invalid_collection_kind'),
};

typedef PersistedCollectionRow = ({
  String kind,
  String id,
  Map<String, String>? data,
  int modified,
  String author,
});

extension AppDatabaseCollections on AppDatabase {
  Stream<void> get collectionChanges => _collectionChanges.stream;

  Future<List<PersistedCollectionRow>> readCollections() =>
      _runDatabaseReadSync((db) {
        final rows = <PersistedCollectionRow>[];
        for (final table in _collectionTables) {
          for (final row in db.select(
            'SELECT kind, id, data, modified, author '
            'FROM $table WHERE data IS NOT NULL',
          )) {
            final kind = row['kind'] as String;
            _collectionTable(kind);
            rows.add((
              kind: kind,
              id: row['id'] as String,
              data: _collectionData(row['data'] as String),
              modified: row['modified'] as int,
              author: row['author'] as String,
            ));
          }
        }
        // Older clients inferred bindings by RJ code, including for foreign works.
        // Keep those rows intact but never publish them as local library targets.
        final device = db.select(
          'SELECT value FROM app_kv_settings WHERE key = ? LIMIT 1',
          [_crossPlatformSyncDeviceIdKey],
        );
        final localId = device.firstOrNull?['value'];
        final origins = <String, String>{};
        for (final row in rows) {
          final data = row.data;
          if (row.kind != 'item' || data?['source'] != 'local') continue;
          final origin = data!.putIfAbsent('origin', () => row.author);
          origins[data['work']!] = origin;
        }
        for (final binding in db.select(
          'SELECT id, data FROM work_collection_bindings',
        )) {
          final data = _collectionData(binding['data'] as String);
          final origin = origins[binding['id']];
          // A full restore rotates the sync ID but keeps local media bindings.
          if (origin == null || origin != (data['owner'] ?? localId)) continue;
          rows.add((
            kind: 'binding',
            id: binding['id'] as String,
            data: data,
            modified: 0,
            author: '',
          ));
        }
        return rows;
      });

  Future<void> writeCollections(
    List<({String kind, String id, Map<String, String>? data})> changes,
  ) async {
    if (changes.isEmpty) return;
    await _runDatabaseWrite(
      (db) => db.transaction((txn) async {
        final author = await _ensureSyncDeviceIdInTxn(
          txn,
          _generateSnapshotLedgerUuidV4,
        );
        // A local edit after observing a newer peer must win even with clock skew.
        final latest =
            sqliteFirstIntValue(
              await txn.rawQuery('''
        SELECT MAX(modified) FROM (
          SELECT MAX(modified) AS modified FROM work_collection_groups
          UNION ALL SELECT MAX(modified) FROM work_collection_items
        )
      '''),
            ) ??
            0;
        final modified = max(
          DateTime.now().millisecondsSinceEpoch,
          latest + 1,
        );
        final batch = txn.batch();
        for (final change in changes) {
          final data = change.data;
          if (change.kind == 'binding') {
            if (data == null) {
              batch.delete(
                'work_collection_bindings',
                where: 'id = ?',
                whereArgs: [change.id],
              );
            } else {
              batch.insert(
                'work_collection_bindings',
                {
                  'id': change.id,
                  'data': jsonEncode({...data, 'owner': author}),
                },
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            }
            continue;
          }
          _writeCollection(batch, (
            kind: change.kind,
            id: change.id,
            data: change.kind == 'item' && data?['source'] == 'local'
                ? {...data!, 'origin': data['origin'] ?? author}
                : data,
            modified: modified,
            author: author,
          ));
        }
        await batch.commit(noResult: true);
      }),
    );
    _collectionChanges.add(null);
  }
}

// Rename and rollback share the transaction that moves path-based labels.
// Keep the original owner even after a restore has rotated the local device ID.
Future<bool> _retargetCollectionBindings(
  Transaction txn,
  String from,
  String to, {
  required bool isFolder,
}) async {
  final batch = txn.batch();
  for (final row in await txn.query('work_collection_bindings')) {
    final rawData = row['data'];
    if (rawData is! String || rawData.isEmpty) {
      AppLogService.warning(
        'work_collection_binding_retarget_invalid_data '
        'id=${row['id']} type=${rawData.runtimeType}',
      );
      continue;
    }
    final Map<String, Object?> data;
    try {
      final decoded = jsonDecode(rawData);
      if (decoded is! Map) {
        AppLogService.warning(
          'work_collection_binding_retarget_invalid_json id=${row['id']}',
        );
        continue;
      }
      data = <String, Object?>{
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    } catch (error) {
      AppLogService.warning(
        'work_collection_binding_retarget_decode_failed '
        'id=${row['id']} type=${error.runtimeType}',
      );
      continue;
    }
    final path = data['path'];
    if (path is! String || path.isEmpty) {
      AppLogService.warning(
        'work_collection_binding_retarget_invalid_path '
        'id=${row['id']} type=${path.runtimeType}',
      );
      continue;
    }
    if (isFolder
        ? !PathMatcher.isWithinOrEqual(path, from)
        : !PathMatcher.equalsNormalized(path, from)) {
      continue;
    }
    data['path'] = PathMatcher.normalize(
      PathMatcher.replaceWithinOrEqual(path, from, to),
    );
    batch.update(
      'work_collection_bindings',
      {'data': jsonEncode(data)},
      where: 'id = ?',
      whereArgs: [row['id']],
    );
  }
  if (batch.length == 0) return false;
  await batch.commit(noResult: true);
  return true;
}

Map<String, String> _collectionData(String json) =>
    Map<String, String>.from(jsonDecode(json) as Map);

Future<List<PersistedCollectionRow>> _portableCollections(
  DatabaseExecutor db, {
  bool visibleOnly = false,
}) async {
  final rows = <PersistedCollectionRow>[];
  for (final table in _collectionTables) {
    for (final row in await db.query(
      table,
      where: visibleOnly ? 'data IS NOT NULL' : null,
    )) {
      final data = row['data'] as String?;
      final kind = row['kind'] as String;
      _collectionTable(kind);
      rows.add((
        kind: kind,
        id: row['id'] as String,
        data: data == null
            ? null
            : _portableCollectionData(kind, _collectionData(data)),
        modified: row['modified'] as int,
        author: row['author'] as String,
      ));
    }
  }
  return rows;
}

// Bindings, file paths and playback URLs must never enter a portable snapshot.
Map<String, String> _portableCollectionData(
  String kind,
  Map<String, String> data,
) {
  const itemFields = ['group', 'work', 'title', 'code', 'created', 'source'];
  final fields = switch (kind) {
    'group' => const ['name', 'created'],
    'groupOrder' || 'itemOrder' => const ['rank'],
    'item' when data['source'] == 'online' => const [
      ...itemFields,
      'onlineId',
      'sourceId',
      'sourceType',
      'circle',
      'tags',
      'voiceActors',
      'release',
      'duration',
      'subtitles',
      'rating',
      'artwork',
      'resources',
    ],
    'item' when data['source'] == 'local' => const [...itemFields, 'origin'],
    _ => throw const FormatException('invalid_collection_record'),
  };
  final result = <String, String>{for (final key in fields) key: ?data[key]};
  if ((kind == 'group' || kind == 'item') &&
          int.tryParse(result['created'] ?? '') == null ||
      kind.endsWith('Order') && int.tryParse(result['rank'] ?? '') == null ||
      kind == 'group' && (result['name']?.trim().isEmpty ?? true) ||
      kind == 'item' &&
          ((result['group']?.isEmpty ?? true) ||
              result['title'] == null ||
              result['source'] == 'online' &&
                  int.tryParse(result['onlineId'] ?? '') == null ||
              (result['work']?.isEmpty ?? true))) {
    throw const FormatException('invalid_collection_record');
  }
  if (result['artwork'] case final String artwork) {
    final uri = Uri.tryParse(artwork);
    if (uri == null ||
        !uri.hasAuthority ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery) {
      result.remove('artwork');
    }
  }
  for (final field in ['tags', 'voiceActors']) {
    if (result[field] case final value?) {
      final list = jsonDecode(value);
      if (list is! List || list.any((v) => v is! String)) {
        throw const FormatException('invalid_collection_metadata');
      }
    }
  }
  if (result['resources'] case final String resources) {
    final entries = jsonDecode(resources);
    if (entries is! List) {
      throw const FormatException('invalid_collection_resources');
    }
    result['resources'] = jsonEncode([
      for (final entry in entries)
        if (entry case {'source': final String source, 'id': final Object id})
          {
            'source': source,
            'id': int.parse(id.toString()),
            if (entry['code'] is String) 'code': entry['code'],
          }
        else
          throw const FormatException('invalid_collection_resource'),
    ]);
  }
  return result;
}

void _writeCollection(Batch batch, PersistedCollectionRow row) {
  final data = row.data;
  batch.insert(_collectionTable(row.kind), {
    'kind': row.kind,
    'id': row.id,
    'author': row.author,
    'modified': row.modified,
    'data': data == null
        ? null
        : jsonEncode(_portableCollectionData(row.kind, data)),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
}

Future<int> _mergeCollections(
  Transaction txn,
  List<PersistedCollectionRow> incoming,
) async {
  if (incoming.isEmpty) return 0;
  final versions = <(String, String), (int, String)>{};
  for (final table in _collectionTables) {
    for (final row in await txn.query(
      table,
      columns: ['kind', 'id', 'modified', 'author'],
    )) {
      versions[(row['kind'] as String, row['id'] as String)] = (
        row['modified'] as int,
        row['author'] as String,
      );
    }
  }
  final updates = <(String, String), PersistedCollectionRow>{};
  for (final row in incoming) {
    final key = (row.kind, row.id);
    final prev = versions[key];
    if (prev != null &&
        (row.modified < prev.$1 ||
            row.modified == prev.$1 && row.author.compareTo(prev.$2) <= 0)) {
      continue;
    }
    versions[key] = (row.modified, row.author);
    updates[key] = row;
  }
  final batch = txn.batch();
  for (final row in updates.values) {
    _writeCollection(batch, row);
  }
  await batch.commit(noResult: true);
  return updates.length;
}
