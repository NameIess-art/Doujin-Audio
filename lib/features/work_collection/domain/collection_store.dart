class CollectionRow {
  const CollectionRow({
    required this.kind,
    required this.id,
    required this.data,
  });

  final String kind;
  final String id;
  final Map<String, String> data;
}

abstract interface class CollectionStore {
  Future<List<CollectionRow>> read();
  Future<void> write(
    List<CollectionRow> upserts,
    List<({String kind, String id})> deletes,
  );
  Stream<void> get changes;
}
