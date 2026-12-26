import '../../core/persistence/app_database.dart';
import '../../features/player/domain/online_subtitle_store.dart';

class SqliteOnlineSubtitleStore implements OnlineSubtitleStore {
  const SqliteOnlineSubtitleStore(this.database);
  final AppDatabase database;

  OnlineSubtitleFile? _file(OnlineSubtitleRow? row) =>
      row == null ? null : OnlineSubtitleFile(row.id, row.name, row.content);

  @override
  Future<({Duration offset, String? selected, OnlineSubtitleFile? file})?> read(
    String key,
  ) async {
    final row = await database.readOnlineSubtitle(key);
    return row == null
        ? null
        : (
            offset: Duration(milliseconds: row.offsetMs),
            selected: row.selected,
            file: _file(row.file),
          );
  }

  @override
  Future<List<({String id, String name})>> versions(String key) =>
      database.listOnlineSubtitles(key);

  @override
  Future<OnlineSubtitleFile?> file(String key, String id) async =>
      _file(await database.onlineSubtitleFile(key, id));

  @override
  Future<void> select(
    String key,
    String? id, {
    OnlineSubtitleFile? file,
    Duration? initialOffset,
  }) => database.writeOnlineSubtitle(
    key,
    id,
    file: file == null
        ? null
        : (id: file.id, name: file.name, content: file.content),
    initialOffset: initialOffset?.inMilliseconds,
  );

  @override
  Future<void> setOffset(String key, Duration offset) =>
      database.writeOnlineOffset(key, offset.inMilliseconds);
}
