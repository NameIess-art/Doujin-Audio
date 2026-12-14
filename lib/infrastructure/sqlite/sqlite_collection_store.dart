import '../../core/persistence/app_database.dart';
import '../../features/work_collection/domain/collection_store.dart';

class SqliteCollectionStore implements CollectionStore {
  SqliteCollectionStore([AppDatabase? database])
    : _database = database ?? AppDatabase.instance;
  final AppDatabase _database;

  @override
  Stream<void> get changes => _database.collectionChanges;

  @override
  Future<List<CollectionRow>> read() async => [
    for (final row in await _database.readCollections())
      CollectionRow(kind: row.kind, id: row.id, data: row.data!),
  ];

  @override
  Future<void> write(
    List<CollectionRow> upserts,
    List<({String kind, String id})> deletes,
  ) => _database.writeCollections([
    for (final row in upserts) (kind: row.kind, id: row.id, data: row.data),
    for (final row in deletes) (kind: row.kind, id: row.id, data: null),
  ]);
}
