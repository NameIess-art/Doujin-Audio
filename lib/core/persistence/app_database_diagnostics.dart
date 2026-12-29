part of 'app_database.dart';

extension AppDatabaseDiagnostics on AppDatabase {
  Future<Map<String, Object?>> loadDiagnosticsSummary() async {
    final db = await _database;
    Future<int> bytes(String suffix) async {
      if (db.path == inMemoryDatabasePath) return 0;
      try {
        return await File('${db.path}$suffix').length();
      } on FileSystemException {
        return 0;
      }
    }

    final counts = await db.runRead((reader) async {
      final rows = await reader.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final names = rows.map((row) => row['name']).toSet();
      final counts = <String, int>{};
      for (final table in const [
        'tracks',
        'library_work_index',
        'asmr_works',
        'listening_history',
        'listening_days',
        'work_collection_groups',
        'work_collection_items',
        'work_collection_bindings',
        'sync_work_states',
        'session_playback_state',
      ]) {
        if (!names.contains(table)) continue;
        try {
          final count = sqliteFirstIntValue(
            await reader.rawQuery('SELECT COUNT(*) FROM "$table"'),
          );
          if (count != null) counts[table] = count;
        } on DatabaseException {
          // Keep independent counts when one table cannot be read.
        }
      }
      return counts;
    });
    return {
      'dbBytes': await bytes(''),
      'walBytes': await bytes('-wal'),
      'rowCounts': counts,
    };
  }
}
