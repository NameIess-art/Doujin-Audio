import 'dart:async';

import 'package:doujin_audio/features/work_collection/domain/collection_store.dart';

class TestCollectionStore implements CollectionStore {
  final rows = <({String kind, String id}), CollectionRow>{};
  final _changes = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<List<CollectionRow>> read() async => rows.values.toList();

  @override
  Future<void> write(
    List<CollectionRow> upserts,
    List<({String kind, String id})> deletes,
  ) async {
    for (final key in deletes) {
      rows.remove(key);
    }
    for (final row in upserts) {
      rows[(kind: row.kind, id: row.id)] = row;
    }
    _changes.add(null);
  }

  Future<void> dispose() => _changes.close();
}
