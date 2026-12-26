import 'dart:typed_data';

class OnlineSubtitleFile {
  const OnlineSubtitleFile(this.id, this.name, this.content);
  final String id;
  final String name;
  final Uint8List content;
}

abstract interface class OnlineSubtitleStore {
  Future<({Duration offset, String? selected, OnlineSubtitleFile? file})?> read(
    String key,
  );
  Future<List<({String id, String name})>> versions(String key);
  Future<OnlineSubtitleFile?> file(String key, String id);
  Future<void> select(
    String key,
    String? id, {
    OnlineSubtitleFile? file,
    Duration? initialOffset,
  });
  Future<void> setOffset(String key, Duration offset);
}
