import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_matcher.dart';

String collectionTargetKey(AudioDetailTarget target) =>
    '${target.targetType.name}:${PathMatcher.equivalenceKey(target.targetPath)}';

class CollectionRow {
  const CollectionRow({
    required this.kind,
    required this.id,
    required this.data,
  });

  factory CollectionRow.binding(String id, AudioDetailTarget target) =>
      CollectionRow(
        kind: 'binding',
        id: id,
        data: {'path': target.targetPath, 'type': target.targetType.name},
      );

  String? get bindingKey => kind == 'binding'
      ? collectionTargetKey(
          AudioDetailTarget(
            targetType: AudioDetailTargetType.values.byName(data['type']!),
            targetPath: data['path']!,
          ),
        )
      : null;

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

extension CollectionBindings on CollectionStore {
  Future<Map<String, String>> readBindingIds() async => {
    for (final row in await read()) ?row.bindingKey: row.id,
  };
}
