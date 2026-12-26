part of 'app_database.dart';

typedef OnlineSubtitleRow = ({String id, String name, Uint8List content});

extension AppDatabaseOnlineSubtitles on AppDatabase {
  Future<({int offsetMs, String? selected, OnlineSubtitleRow? file})?>
  readOnlineSubtitle(String key) => _runDatabaseReadSync((db) {
    final row = db
        .select(
          '''
      SELECT t.offset_ms,t.selected_id,f.id,f.name,f.content
      FROM online_subtitle_tracks t LEFT JOIN online_subtitle_files f
      ON f.track_key=t.track_key AND f.id=t.selected_id WHERE t.track_key=?
    ''',
          [key],
        )
        .singleOrNull;
    if (row == null) return null;
    return (
      offsetMs: row['offset_ms'] as int,
      selected: row['selected_id'] as String?,
      file: row['id'] == null ? null : _onlineFile(row),
    );
  });

  Future<List<({String id, String name})>> listOnlineSubtitles(
    String key,
  ) => _runDatabaseReadSync(
    (db) => [
      for (final row in db.select(
        'SELECT id,name FROM online_subtitle_files WHERE track_key=? ORDER BY updated_at DESC,id',
        [key],
      ))
        (id: row['id'] as String, name: row['name'] as String),
    ],
  );

  Future<OnlineSubtitleRow?> onlineSubtitleFile(
    String key,
    String id,
  ) => _runDatabaseReadSync((db) {
    final row = db.select(
      'SELECT id,name,content FROM online_subtitle_files WHERE track_key=? AND id=?',
      [key, id],
    ).singleOrNull;
    return row == null ? null : _onlineFile(row);
  });

  Future<void> writeOnlineSubtitle(
    String key,
    String? selected, {
    OnlineSubtitleRow? file,
    int? initialOffset,
  }) => _runDatabaseWriteSync((db) {
    if (file != null) {
      db.execute(
        'INSERT INTO online_subtitle_files(track_key,id,name,content,updated_at) VALUES(?,?,?,?,?) ON CONFLICT(track_key,id) DO UPDATE SET name=excluded.name,content=excluded.content,updated_at=excluded.updated_at',
        [
          key,
          file.id,
          file.name,
          file.content,
          DateTime.now().microsecondsSinceEpoch,
        ],
      );
    }
    db.execute(
      'INSERT INTO online_subtitle_tracks(track_key,selected_id,offset_ms) VALUES(?,?,?) ON CONFLICT(track_key) DO UPDATE SET selected_id=excluded.selected_id',
      [key, selected, initialOffset ?? 0],
    );
  }, transactional: true);

  Future<void> writeOnlineOffset(
    String key,
    int milliseconds,
  ) => _runDatabaseWriteSync((db) {
    db.execute(
      'INSERT INTO online_subtitle_tracks(track_key,offset_ms) VALUES(?,?) ON CONFLICT(track_key) DO UPDATE SET offset_ms=excluded.offset_ms',
      [key, milliseconds],
    );
  });
}

OnlineSubtitleRow _onlineFile(Map<String, Object?> row) => (
  id: row['id'] as String,
  name: row['name'] as String,
  content: row['content'] as Uint8List,
);
