import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

const String inMemoryDatabasePath = ':memory:';

enum ConflictAlgorithm { rollback, abort, fail, ignore, replace }

String _conflictClause(ConflictAlgorithm? algorithm) => switch (algorithm) {
  null => '',
  ConflictAlgorithm.rollback => 'OR ROLLBACK ',
  ConflictAlgorithm.abort => 'OR ABORT ',
  ConflictAlgorithm.fail => 'OR FAIL ',
  ConflictAlgorithm.ignore => 'OR IGNORE ',
  ConflictAlgorithm.replace => 'OR REPLACE ',
};

class DatabaseException implements Exception {
  const DatabaseException(
    this.message, {
    this.resultCode,
    this.extendedResultCode,
    this.causingStatement,
  });

  factory DatabaseException.fromSqlite(sqlite.SqliteException error) {
    return DatabaseException(
      error.message,
      resultCode: error.resultCode,
      extendedResultCode: error.extendedResultCode,
      causingStatement: error.causingStatement,
    );
  }

  final String message;
  final int? resultCode;
  final int? extendedResultCode;
  final String? causingStatement;

  bool isUniqueConstraintError() =>
      resultCode == 19 &&
      (extendedResultCode == 2067 ||
          extendedResultCode == 1555 ||
          message.contains('UNIQUE constraint failed'));

  bool isReadOnlyError() => resultCode == 8;

  bool isDatabaseClosedError() => message == 'Database is closed';

  @override
  String toString() {
    final buffer = StringBuffer('DatabaseException($message');
    if (resultCode != null) {
      buffer.write(', code: $resultCode');
      if (extendedResultCode != null && extendedResultCode != resultCode) {
        buffer.write('/$extendedResultCode');
      }
    }
    if (causingStatement != null && causingStatement!.isNotEmpty) {
      buffer.write(', sql: $causingStatement');
    }
    buffer.write(')');
    return buffer.toString();
  }
}

int? sqliteFirstIntValue(List<Map<String, Object?>> rows) {
  if (rows.isEmpty) return null;
  final firstRow = rows.first;
  if (firstRow.isEmpty) return null;
  final value = firstRow.values.first;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

/// Synchronous direct-FFI SQLite handle backed by `package:sqlite3` with a
/// per-connection LRU prepared-statement cache.
///
/// Exposed to callbacks passed to [SqliteDatabase.runReadSync] and
/// [SqliteDatabase.runWriteSync], allowing multi-query reads and row decoding
/// to run directly inside a worker isolate without extra IPC round-trips.
class SyncSqliteDatabase {
  SyncSqliteDatabase(this._db, {int statementCacheCapacity = 128})
    : _statementCacheCapacity = statementCacheCapacity;

  final sqlite.Database _db;
  final int _statementCacheCapacity;
  final LinkedHashMap<String, sqlite.PreparedStatement> _stmtCache =
      LinkedHashMap<String, sqlite.PreparedStatement>();
  bool _disposed = false;

  sqlite.Database get rawDatabase {
    _ensureOpen();
    return _db;
  }

  bool get isOpen => !_disposed;
  bool get autocommit => _db.autocommit;

  int getVersion() {
    _ensureOpen();
    try {
      return _db.userVersion;
    } on sqlite.SqliteException catch (error) {
      throw DatabaseException.fromSqlite(error);
    }
  }

  void setVersion(int version) {
    _ensureOpen();
    try {
      _db.userVersion = version;
    } on sqlite.SqliteException catch (error) {
      throw DatabaseException.fromSqlite(error);
    }
  }

  sqlite.ResultSet select(String sql, [List<Object?>? arguments]) {
    _ensureOpen();
    try {
      final args = arguments ?? const <Object?>[];
      if (_isCacheableSql(sql)) {
        final stmt = _prepareCached(sql);
        return stmt.select(args);
      }
      return _db.select(sql, args);
    } on sqlite.SqliteException catch (error) {
      throw DatabaseException.fromSqlite(error);
    }
  }

  List<Map<String, Object?>> rawQuery(String sql, [List<Object?>? arguments]) {
    return _materializeResultSet(select(sql, arguments));
  }

  List<Map<String, Object?>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) {
    final sql = _buildSelectSql(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
    return rawQuery(sql, whereArgs);
  }

  void execute(String sql, [List<Object?>? arguments]) {
    _ensureOpen();
    try {
      if (_shouldInvalidateStatementCache(sql)) {
        clearStatementCache();
      }
      final args = arguments;
      if (args == null || args.isEmpty) {
        if (_isCacheableSql(sql)) {
          _prepareCached(sql).execute(const <Object?>[]);
        } else {
          _db.execute(sql);
        }
        return;
      }
      if (_isCacheableSql(sql)) {
        _prepareCached(sql).execute(args);
      } else {
        _db.execute(sql, args);
      }
    } on sqlite.SqliteException catch (error) {
      throw DatabaseException.fromSqlite(error);
    }
  }

  int rawInsert(String sql, [List<Object?>? arguments]) {
    execute(sql, arguments);
    return _db.updatedRows == 0 ? 0 : _db.lastInsertRowId;
  }

  int insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildInsertSql(
      table,
      values,
      conflictAlgorithm: conflictAlgorithm,
    );
    return rawInsert(built.sql, built.args);
  }

  int rawUpdate(String sql, [List<Object?>? arguments]) {
    execute(sql, arguments);
    return _db.updatedRows;
  }

  int update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildUpdateSql(
      table,
      values,
      where: where,
      whereArgs: whereArgs,
      conflictAlgorithm: conflictAlgorithm,
    );
    return rawUpdate(built.sql, built.args);
  }

  int rawDelete(String sql, [List<Object?>? arguments]) {
    execute(sql, arguments);
    return _db.updatedRows;
  }

  int delete(String table, {String? where, List<Object?>? whereArgs}) {
    final sql = _buildDeleteSql(table, where: where);
    return rawDelete(sql, whereArgs);
  }

  T transaction<T>(
    T Function(SyncSqliteDatabase db) action, {
    bool immediate = true,
  }) {
    _ensureOpen();
    final manageTransaction = _db.autocommit;
    if (manageTransaction) {
      execute(immediate ? 'BEGIN IMMEDIATE' : 'BEGIN');
    }
    try {
      final result = action(this);
      if (manageTransaction && !_db.autocommit) {
        execute('COMMIT');
      }
      return result;
    } catch (_) {
      if (manageTransaction && !_db.autocommit) {
        try {
          execute('ROLLBACK');
        } catch (_) {
          // SQLite may already have rolled back on constraint/IO failure.
        }
      }
      rethrow;
    }
  }

  List<Object?> _executeBatch(
    List<_BatchOp> ops, {
    required bool transactional,
    required bool continueOnError,
    required bool noResult,
  }) {
    List<Object?> run() {
      final results = noResult ? const <Object?>[] : <Object?>[];
      for (final op in ops) {
        try {
          final Object? value = switch (op.kind) {
            _BatchOpKind.execute => () {
              execute(op.sql, op.args);
              return null;
            }(),
            _BatchOpKind.rawQuery => rawQuery(op.sql, op.args),
            _BatchOpKind.rawInsert => rawInsert(op.sql, op.args),
            _BatchOpKind.rawUpdate => rawUpdate(op.sql, op.args),
            _BatchOpKind.rawDelete => rawDelete(op.sql, op.args),
          };
          if (!noResult) {
            results.add(value);
          }
        } catch (error) {
          if (!continueOnError) rethrow;
          if (!noResult) {
            results.add(error);
          }
        }
      }
      return results;
    }

    if (transactional && _db.autocommit) {
      return transaction((_) => run());
    }
    return run();
  }

  void clearStatementCache() {
    if (_stmtCache.isEmpty) return;
    for (final stmt in _stmtCache.values) {
      stmt.close();
    }
    _stmtCache.clear();
  }

  void close({bool runOptimize = false}) {
    if (_disposed) return;
    _disposed = true;
    clearStatementCache();
    if (runOptimize) {
      try {
        _db.execute('PRAGMA optimize');
      } catch (_) {
        // Closing must proceed even if planner optimization cannot run.
      }
    }
    _db.close();
  }

  void _ensureOpen() {
    if (_disposed) {
      throw const DatabaseException('Database is closed');
    }
  }

  sqlite.PreparedStatement _prepareCached(String sql) {
    final existing = _stmtCache.remove(sql);
    if (existing != null) {
      _stmtCache[sql] = existing;
      return existing;
    }
    final prepared = _db.prepare(sql, persistent: true);
    if (_stmtCache.length >= _statementCacheCapacity) {
      final oldestKey = _stmtCache.keys.first;
      _stmtCache.remove(oldestKey)?.close();
    }
    _stmtCache[sql] = prepared;
    return prepared;
  }
}

abstract class SqliteExecutor {
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  });

  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]);

  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  });

  Future<int> rawInsert(String sql, [List<Object?>? arguments]);

  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  });

  Future<int> rawUpdate(String sql, [List<Object?>? arguments]);

  Future<int> delete(String table, {String? where, List<Object?>? whereArgs});

  Future<int> rawDelete(String sql, [List<Object?>? arguments]);

  Future<void> execute(String sql, [List<Object?>? arguments]);

  SqliteBatch batch();
}

typedef DatabaseExecutor = SqliteExecutor;
typedef Transaction = SqliteTransaction;
typedef Batch = SqliteBatch;
typedef Database = SqliteDatabase;

class SqliteBatch {
  SqliteBatch._(this._commit);

  final Future<List<Object?>> Function(
    List<_BatchOp> ops, {
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  })
  _commit;

  final List<_BatchOp> _ops = <_BatchOp>[];

  int get length => _ops.length;

  void execute(String sql, [List<Object?>? arguments]) {
    _ops.add(_BatchOp(_BatchOpKind.execute, sql, arguments));
  }

  void rawQuery(String sql, [List<Object?>? arguments]) {
    _ops.add(_BatchOp(_BatchOpKind.rawQuery, sql, arguments));
  }

  void query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) {
    _ops.add(
      _BatchOp(
        _BatchOpKind.rawQuery,
        _buildSelectSql(
          table,
          distinct: distinct,
          columns: columns,
          where: where,
          groupBy: groupBy,
          having: having,
          orderBy: orderBy,
          limit: limit,
          offset: offset,
        ),
        whereArgs,
      ),
    );
  }

  void rawInsert(String sql, [List<Object?>? arguments]) {
    _ops.add(_BatchOp(_BatchOpKind.rawInsert, sql, arguments));
  }

  void insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildInsertSql(
      table,
      values,
      conflictAlgorithm: conflictAlgorithm,
    );
    _ops.add(_BatchOp(_BatchOpKind.rawInsert, built.sql, built.args));
  }

  void rawUpdate(String sql, [List<Object?>? arguments]) {
    _ops.add(_BatchOp(_BatchOpKind.rawUpdate, sql, arguments));
  }

  void update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildUpdateSql(
      table,
      values,
      where: where,
      whereArgs: whereArgs,
      conflictAlgorithm: conflictAlgorithm,
    );
    _ops.add(_BatchOp(_BatchOpKind.rawUpdate, built.sql, built.args));
  }

  void rawDelete(String sql, [List<Object?>? arguments]) {
    _ops.add(_BatchOp(_BatchOpKind.rawDelete, sql, arguments));
  }

  void delete(String table, {String? where, List<Object?>? whereArgs}) {
    _ops.add(
      _BatchOp(
        _BatchOpKind.rawDelete,
        _buildDeleteSql(table, where: where),
        whereArgs,
      ),
    );
  }

  Future<List<Object?>> apply({bool? noResult, bool? continueOnError}) =>
      commit(
        exclusive: false,
        noResult: noResult,
        continueOnError: continueOnError,
      );

  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) {
    if (_ops.isEmpty) {
      return Future<List<Object?>>.value(const <Object?>[]);
    }
    final snapshot = List<_BatchOp>.of(_ops, growable: false);
    return _commit(
      snapshot,
      exclusive: exclusive,
      noResult: noResult,
      continueOnError: continueOnError,
    );
  }
}

class SqliteTransaction implements SqliteExecutor {
  SqliteTransaction._(this._owner);

  final SqliteDatabase _owner;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => _owner._execRawQueryUnlocked(
    _buildSelectSql(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ),
    whereArgs,
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _owner._execRawQueryUnlocked(sql, arguments);

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildInsertSql(
      table,
      values,
      conflictAlgorithm: conflictAlgorithm,
    );
    return _owner._execRawInsertUnlocked(built.sql, built.args);
  }

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      _owner._execRawInsertUnlocked(sql, arguments);

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildUpdateSql(
      table,
      values,
      where: where,
      whereArgs: whereArgs,
      conflictAlgorithm: conflictAlgorithm,
    );
    return _owner._execRawUpdateUnlocked(built.sql, built.args);
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      _owner._execRawUpdateUnlocked(sql, arguments);

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _owner._execRawDeleteUnlocked(
        _buildDeleteSql(table, where: where),
        whereArgs,
      );

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      _owner._execRawDeleteUnlocked(sql, arguments);

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      _owner._execVoidUnlocked(sql, arguments);

  @override
  SqliteBatch batch() => SqliteBatch._(
    (ops, {exclusive, noResult, continueOnError}) =>
        _owner._execBatchUnlocked(
          ops,
          transactional: false,
          noResult: noResult ?? false,
          continueOnError: continueOnError ?? false,
        ),
  );
}

class _ReadPoolExecutor implements SqliteExecutor {
  _ReadPoolExecutor(this._database, this._worker);

  final SqliteDatabase _database;
  final _IsolateSqliteWorker _worker;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => rawQuery(
    _buildSelectSql(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ),
    whereArgs,
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    if (_database._isClosed) {
      return Future<List<Map<String, Object?>>>.error(
        const DatabaseException('Database is closed'),
      );
    }
    return _worker.rawQuery(sql, arguments);
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) => Future<int>.error(
    const DatabaseException(
      'Attempted write on a read-only WAL worker connection',
      resultCode: 8,
    ),
  );

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      Future<int>.error(
        const DatabaseException(
          'Attempted write on a read-only WAL worker connection',
          resultCode: 8,
        ),
      );

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => Future<int>.error(
    const DatabaseException(
      'Attempted write on a read-only WAL worker connection',
      resultCode: 8,
    ),
  );

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      Future<int>.error(
        const DatabaseException(
          'Attempted write on a read-only WAL worker connection',
          resultCode: 8,
        ),
      );

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      Future<int>.error(
        const DatabaseException(
          'Attempted write on a read-only WAL worker connection',
          resultCode: 8,
        ),
      );

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      Future<int>.error(
        const DatabaseException(
          'Attempted write on a read-only WAL worker connection',
          resultCode: 8,
        ),
      );

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      Future<void>.error(
        const DatabaseException(
          'Attempted write on a read-only WAL worker connection',
          resultCode: 8,
        ),
      );

  @override
  SqliteBatch batch() => SqliteBatch._(
    (_, {exclusive, noResult, continueOnError}) => Future<List<Object?>>.error(
      const DatabaseException(
        'Attempted batch write on a read-only WAL worker connection',
        resultCode: 8,
      ),
    ),
  );
}

/// Direct-FFI SQLite database with a dedicated Writer Worker Isolate and a
/// lazily-scaled Read-Only WAL Worker Isolate pool for file-backed databases.
///
/// In-memory databases (`:memory:`) execute locally without spawning isolates
/// so unit tests stay fast and deterministic.
class SqliteDatabase implements SqliteExecutor {
  SqliteDatabase._local({
    required this.path,
    required SyncSqliteDatabase localDb,
    required this.isReadOnly,
  }) : _localDb = localDb,
       _writer = null,
       _maxReadWorkers = 0,
       _readerCacheSizeKiB = 0,
       _readerMmapSizeBytes = 0;

  SqliteDatabase._pooled({
    required this.path,
    required _IsolateSqliteWorker writer,
    required this.isReadOnly,
    required int maxReadWorkers,
    required int readerCacheSizeKiB,
    required int readerMmapSizeBytes,
  }) : _localDb = null,
       _writer = writer,
       _maxReadWorkers = maxReadWorkers,
       _readerCacheSizeKiB = readerCacheSizeKiB,
       _readerMmapSizeBytes = readerMmapSizeBytes;

  static SqliteDatabase inMemory() {
    return SqliteDatabase._local(
      path: inMemoryDatabasePath,
      localDb: SyncSqliteDatabase(sqlite.sqlite3.openInMemory()),
      isReadOnly: false,
    );
  }

  static Future<SqliteDatabase> open(
    String path, {
    int? version,
    bool readOnly = false,
    int readPoolSize = 0,
    Future<void> Function(SqliteDatabase db)? onConfigure,
    Future<void> Function(SqliteDatabase db, int version)? onCreate,
    Future<void> Function(SqliteDatabase db, int oldVersion, int newVersion)?
    onUpgrade,
  }) async {
    if (path == inMemoryDatabasePath) {
      final db = SqliteDatabase.inMemory();
      try {
        await db._initializeSchema(
          version: version,
          readOnly: readOnly,
          onConfigure: onConfigure,
          onCreate: onCreate,
          onUpgrade: onUpgrade,
        );
      } catch (_) {
        await db.close();
        rethrow;
      }
      return db;
    }

    final normalizedPath = p.normalize(path);
    if (!readOnly) {
      await Directory(p.dirname(normalizedPath)).create(recursive: true);
    }

    final writer = await _IsolateSqliteWorker.spawn(
      path: normalizedPath,
      readOnly: readOnly,
      cacheSizeKiB: Platform.isWindows ? 32768 : 16384,
      mmapSizeBytes: Platform.isWindows ? 268435456 : 67108864,
    );
    final db = SqliteDatabase._pooled(
      path: normalizedPath,
      writer: writer,
      isReadOnly: readOnly,
      maxReadWorkers: readOnly ? 0 : readPoolSize,
      readerCacheSizeKiB: Platform.isWindows ? 16384 : 8192,
      readerMmapSizeBytes: Platform.isWindows ? 268435456 : 67108864,
    );
    try {
      await db._initializeSchema(
        version: version,
        readOnly: readOnly,
        onConfigure: onConfigure,
        onCreate: onCreate,
        onUpgrade: onUpgrade,
      );
      if (!readOnly && db._maxReadWorkers > 0) {
        final modeRows = await db._execRawQueryUnlocked('PRAGMA journal_mode');
        final mode = (modeRows.firstOrNull?.values.first as String?)
            ?.toLowerCase();
        db._walReadPoolEnabled = mode == 'wal';
      }
    } catch (_) {
      await db.close();
      rethrow;
    }
    return db;
  }

  final String path;
  final bool isReadOnly;
  final SyncSqliteDatabase? _localDb;
  final _IsolateSqliteWorker? _writer;
  final int _maxReadWorkers;
  final int _readerCacheSizeKiB;
  final int _readerMmapSizeBytes;

  bool _walReadPoolEnabled = false;
  bool _isClosed = false;
  Future<void>? _closeFuture;
  bool _inLifecycleHook = false;

  // Serializes all write operations and explicit transactions on the writer.
  bool _writerBusy = false;
  final Queue<bool Function()> _writerQueue = Queue<bool Function()>();
  Completer<void>? _writerDrained;

  // Lazily-grown pool of read-only WAL worker isolates.
  final List<_IsolateSqliteWorker> _readWorkers = <_IsolateSqliteWorker>[];
  final List<Future<_IsolateSqliteWorker>> _spawningReadWorkers =
      <Future<_IsolateSqliteWorker>>[];
  int _activeReads = 0;
  Completer<void>? _readsDrained;

  bool get isOpen => !_isClosed;
  bool get hasWalReadPool => _walReadPoolEnabled && _maxReadWorkers > 0;
  int get activeReadWorkerCount => _readWorkers.length;

  Future<void> _initializeSchema({
    required int? version,
    required bool readOnly,
    Future<void> Function(SqliteDatabase db)? onConfigure,
    Future<void> Function(SqliteDatabase db, int version)? onCreate,
    Future<void> Function(SqliteDatabase db, int oldVersion, int newVersion)?
    onUpgrade,
  }) async {
    _inLifecycleHook = true;
    try {
      if (onConfigure != null) {
        await onConfigure(this);
      }
      if (readOnly || version == null) return;
      final currentVersion = await _getVersionUnlocked();
      if (currentVersion == version) return;
      final fkRows = await _execRawQueryUnlocked('PRAGMA foreign_keys');
      final restoreForeignKeys =
          (fkRows.firstOrNull?.values.first as num?)?.toInt() == 1;
      if (restoreForeignKeys) {
        await _execVoidUnlocked('PRAGMA foreign_keys = OFF');
      }
      try {
        await _execVoidUnlocked('BEGIN IMMEDIATE');
        try {
          if (currentVersion == 0) {
            if (onCreate != null) {
              await onCreate(this, version);
            }
          } else if (currentVersion < version) {
            if (onUpgrade != null) {
              await onUpgrade(this, currentVersion, version);
            }
          }
          await _setVersionUnlocked(version);
          await _execVoidUnlocked('COMMIT');
        } catch (_) {
          try {
            await _execVoidUnlocked('ROLLBACK');
          } catch (_) {
            // Ignore rollback failure when SQLite already aborted the transaction.
          }
          rethrow;
        }
      } finally {
        if (restoreForeignKeys) {
          await _execVoidUnlocked('PRAGMA foreign_keys = ON');
        }
      }
    } finally {
      _inLifecycleHook = false;
    }
  }

  Future<int> getVersion() => _runLocalOrSerialized(
    (local) => local.getVersion(),
    (writer) => writer.getVersion(),
  );

  Future<void> setVersion(int version) => _runLocalOrSerialized(
    (local) => local.setVersion(version),
    (writer) => writer.setVersion(version),
  );

  Future<T> transaction<T>(Future<T> Function(SqliteTransaction txn) action) {
    return _runSerializedWriter(() async {
      await _execVoidUnlocked('BEGIN IMMEDIATE');
      try {
        final txn = SqliteTransaction._(this);
        final result = await action(txn);
        await _execVoidUnlocked('COMMIT');
        return result;
      } catch (_) {
        try {
          await _execVoidUnlocked('ROLLBACK');
        } catch (_) {
          // Ignore rollback failure if SQLite already rolled back.
        }
        rethrow;
      }
    });
  }

  /// Runs an async read callback on a read-only WAL worker isolate when
  /// available, so reads execute in parallel without waiting behind writes.
  Future<T> runRead<T>(Future<T> Function(SqliteExecutor db) action) async {
    _ensureOpen();
    if (!hasWalReadPool) {
      return action(this);
    }
    _activeReads++;
    try {
      final worker = await _acquireReadWorker();
      final executor = _ReadPoolExecutor(this, worker);
      return await action(executor);
    } finally {
      _releaseReadSlot();
    }
  }

  /// Runs a synchronous read + Dart row decoding callback directly inside a
  /// read-only WAL worker isolate (1 IPC round-trip, zero `compute()` copy).
  ///
  /// The [action] closure must only capture sendable values (top-level/static
  /// functions, primitives, lists, maps, immutable records).
  Future<T> runReadSync<T>(T Function(SyncSqliteDatabase db) action) async {
    _ensureOpen();
    if (!hasWalReadPool) {
      return _runLocalOrSerialized(
        action,
        (writer) => writer.runSync<T>(action),
      );
    }
    _activeReads++;
    try {
      final worker = await _acquireReadWorker();
      return await worker.runSync<T>(action);
    } finally {
      _releaseReadSlot();
    }
  }

  /// Runs a synchronous write callback (optionally in a transaction) directly
  /// inside the dedicated Writer Worker Isolate in a single IPC round-trip.
  Future<T> runWriteSync<T>(
    T Function(SyncSqliteDatabase db) action, {
    bool transactional = false,
  }) {
    return _runLocalOrSerialized(
      (local) => transactional ? local.transaction(action) : action(local),
      (writer) => writer.runSync<T>(action, transactional: transactional),
    );
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => rawQuery(
    _buildSelectSql(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ),
    whereArgs,
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _runLocalOrSerialized(
    (local) => local.rawQuery(sql, arguments),
    (writer) => writer.rawQuery(sql, arguments),
  );

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildInsertSql(
      table,
      values,
      conflictAlgorithm: conflictAlgorithm,
    );
    return rawInsert(built.sql, built.args);
  }

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      _runLocalOrSerialized(
        (local) => local.rawInsert(sql, arguments),
        (writer) => writer.rawInsert(sql, arguments),
      );

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    final built = _buildUpdateSql(
      table,
      values,
      where: where,
      whereArgs: whereArgs,
      conflictAlgorithm: conflictAlgorithm,
    );
    return rawUpdate(built.sql, built.args);
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      _runLocalOrSerialized(
        (local) => local.rawUpdate(sql, arguments),
        (writer) => writer.rawUpdate(sql, arguments),
      );

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      rawDelete(_buildDeleteSql(table, where: where), whereArgs);

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      _runLocalOrSerialized(
        (local) => local.rawDelete(sql, arguments),
        (writer) => writer.rawDelete(sql, arguments),
      );

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      _runLocalOrSerialized(
        (local) => local.execute(sql, arguments),
        (writer) => writer.execute(sql, arguments),
      );

  @override
  SqliteBatch batch() => SqliteBatch._(
    (ops, {exclusive, noResult, continueOnError}) => _runLocalOrSerialized(
      (local) => local._executeBatch(
        ops,
        transactional: exclusive ?? true,
        noResult: noResult ?? false,
        continueOnError: continueOnError ?? false,
      ),
      (writer) => writer.executeBatch(
        ops,
        transactional: exclusive ?? true,
        noResult: noResult ?? false,
        continueOnError: continueOnError ?? false,
      ),
    ),
  );

  Future<void> close() {
    final pending = _closeFuture;
    if (pending != null) return pending;
    _isClosed = true;
    final closing = _closeInternal();
    _closeFuture = closing;
    return closing;
  }

  Future<void> _closeInternal() async {
    // Wait for any in-flight write/transaction to complete cleanly.
    if (_writerBusy) {
      final drained = _writerDrained ??= Completer<void>();
      await drained.future;
    }

    // Wait for any in-flight pooled reads and in-progress worker spawns.
    if (_activeReads > 0) {
      final drained = _readsDrained ??= Completer<void>();
      await drained.future;
    }
    if (_spawningReadWorkers.isNotEmpty) {
      final spawns = List<Future<_IsolateSqliteWorker>>.of(
        _spawningReadWorkers,
      );
      await Future.wait(
        spawns.map((future) => future.then((_) {}, onError: (_, _) {})),
      );
    }

    // Close all read-only WAL workers FIRST so the writer holds the final
    // database handle and can cleanly checkpoint/truncate the WAL on close
    // (critical on Windows to release all file locks before rename/delete).
    if (_readWorkers.isNotEmpty) {
      final workers = List<_IsolateSqliteWorker>.of(_readWorkers);
      _readWorkers.clear();
      await Future.wait(workers.map((worker) => worker.close()));
    }

    final local = _localDb;
    if (local != null) {
      local.close(runOptimize: !isReadOnly);
    }
    final writer = _writer;
    if (writer != null) {
      await writer.close(runOptimize: !isReadOnly);
    }
  }

  Future<_IsolateSqliteWorker> _acquireReadWorker() async {
    // Prefer an idle existing worker first.
    _IsolateSqliteWorker? leastBusy;
    for (final worker in _readWorkers) {
      if (worker.inFlight == 0) return worker;
      if (leastBusy == null || worker.inFlight < leastBusy.inFlight) {
        leastBusy = worker;
      }
    }

    // Scale the read pool lazily up to `_maxReadWorkers` when concurrent reads
    // arrive (e.g. cold-start parallel queries or active UI scrolling).
    final totalWorkers = _readWorkers.length + _spawningReadWorkers.length;
    if (totalWorkers < _maxReadWorkers && !_isClosed) {
      final spawnFuture = _IsolateSqliteWorker.spawn(
        path: path,
        readOnly: true,
        cacheSizeKiB: _readerCacheSizeKiB,
        mmapSizeBytes: _readerMmapSizeBytes,
      );
      _spawningReadWorkers.add(spawnFuture);
      try {
        final worker = await spawnFuture;
        if (_isClosed) {
          await worker.close();
          throw const DatabaseException('Database is closed');
        }
        _readWorkers.add(worker);
        return worker;
      } finally {
        _spawningReadWorkers.remove(spawnFuture);
      }
    }

    if (leastBusy != null) return leastBusy;
    if (_spawningReadWorkers.isNotEmpty) {
      final worker = await _spawningReadWorkers.first;
      _ensureOpen();
      return worker;
    }
    throw const DatabaseException('Database is closed');
  }

  void _releaseReadSlot() {
    _activeReads--;
    if (_activeReads == 0) {
      _readsDrained?.complete();
      _readsDrained = null;
    }
  }

  Future<T> _runLocalOrSerialized<T>(
    T Function(SyncSqliteDatabase local) localAction,
    Future<T> Function(_IsolateSqliteWorker writer) writerAction,
  ) {
    final local = _localDb;
    if (local != null) {
      if (_inLifecycleHook || !_writerBusy) {
        if (!_inLifecycleHook && _isClosed) {
          return Future<T>.error(const DatabaseException('Database is closed'));
        }
        try {
          return Future<T>.value(localAction(local));
        } catch (error, stackTrace) {
          return Future<T>.error(error, stackTrace);
        }
      }
      return _runSerializedWriter(() {
        try {
          return Future<T>.value(localAction(local));
        } catch (error, stackTrace) {
          return Future<T>.error(error, stackTrace);
        }
      });
    }
    return _runSerializedWriter(() => writerAction(_writer!));
  }

  Future<T> _runSerializedWriter<T>(Future<T> Function() action) {
    if (_inLifecycleHook) {
      return action();
    }
    if (_isClosed) {
      return Future<T>.error(const DatabaseException('Database is closed'));
    }
    final completer = Completer<T>();

    bool runNow() {
      if (_isClosed) {
        completer.completeError(const DatabaseException('Database is closed'));
        return true;
      }
      Future<T> future;
      try {
        future = action();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
        return true;
      }
      future.then(
        (value) {
          completer.complete(value);
          _pumpWriterQueue();
        },
        onError: (Object error, StackTrace stackTrace) {
          completer.completeError(error, stackTrace);
          _pumpWriterQueue();
        },
      );
      return false;
    }

    if (!_writerBusy) {
      _writerBusy = true;
      if (runNow()) {
        _pumpWriterQueue();
      }
    } else {
      _writerQueue.addLast(runNow);
    }
    return completer.future;
  }

  void _pumpWriterQueue() {
    while (_writerQueue.isNotEmpty) {
      final next = _writerQueue.removeFirst();
      if (!next()) {
        return;
      }
    }
    _writerBusy = false;
    _writerDrained?.complete();
    _writerDrained = null;
  }

  void _ensureOpen() {
    if (_isClosed) {
      throw const DatabaseException('Database is closed');
    }
  }

  Future<int> _getVersionUnlocked() {
    final local = _localDb;
    if (local != null) return Future<int>.value(local.getVersion());
    return _writer!.getVersion();
  }

  Future<void> _setVersionUnlocked(int version) {
    final local = _localDb;
    if (local != null) {
      local.setVersion(version);
      return Future<void>.value();
    }
    return _writer!.setVersion(version);
  }

  Future<List<Map<String, Object?>>> _execRawQueryUnlocked(
    String sql, [
    List<Object?>? args,
  ]) {
    final local = _localDb;
    if (local != null) {
      return Future<List<Map<String, Object?>>>.value(
        local.rawQuery(sql, args),
      );
    }
    return _writer!.rawQuery(sql, args);
  }

  Future<int> _execRawInsertUnlocked(String sql, List<Object?>? args) {
    final local = _localDb;
    if (local != null) return Future<int>.value(local.rawInsert(sql, args));
    return _writer!.rawInsert(sql, args);
  }

  Future<int> _execRawUpdateUnlocked(String sql, List<Object?>? args) {
    final local = _localDb;
    if (local != null) return Future<int>.value(local.rawUpdate(sql, args));
    return _writer!.rawUpdate(sql, args);
  }

  Future<int> _execRawDeleteUnlocked(String sql, List<Object?>? args) {
    final local = _localDb;
    if (local != null) return Future<int>.value(local.rawDelete(sql, args));
    return _writer!.rawDelete(sql, args);
  }

  Future<void> _execVoidUnlocked(String sql, [List<Object?>? args]) {
    final local = _localDb;
    if (local != null) {
      local.execute(sql, args);
      return Future<void>.value();
    }
    return _writer!.execute(sql, args);
  }

  Future<List<Object?>> _execBatchUnlocked(
    List<_BatchOp> ops, {
    required bool transactional,
    required bool noResult,
    required bool continueOnError,
  }) {
    final local = _localDb;
    if (local != null) {
      return Future<List<Object?>>.value(
        local._executeBatch(
          ops,
          transactional: transactional,
          continueOnError: continueOnError,
          noResult: noResult,
        ),
      );
    }
    return _writer!.executeBatch(
      ops,
      transactional: transactional,
      continueOnError: continueOnError,
      noResult: noResult,
    );
  }
}

// ---------------------------------------------------------------------------
// Dedicated SQLite Worker Isolate
// ---------------------------------------------------------------------------

class _IsolateSqliteWorker {
  _IsolateSqliteWorker._(this._sendPort, this._receivePort, this._exitDone) {
    _receivePort.listen(_onMessage);
  }

  final SendPort _sendPort;
  final ReceivePort _receivePort;
  final Future<void> _exitDone;
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  int _nextId = 1;
  int _inFlight = 0;
  bool _closed = false;

  int get inFlight => _inFlight;

  static Future<_IsolateSqliteWorker> spawn({
    required String path,
    required bool readOnly,
    required int cacheSizeKiB,
    required int mmapSizeBytes,
  }) async {
    final readyPort = ReceivePort();
    final exitPort = ReceivePort();
    final exitDone = exitPort.first.then((_) {
      exitPort.close();
    });

    try {
      await Isolate.spawn<_WorkerBootstrap>(
        _sqliteWorkerMain,
        _WorkerBootstrap(
          replyPort: readyPort.sendPort,
          path: path,
          readOnly: readOnly,
          cacheSizeKiB: cacheSizeKiB,
          mmapSizeBytes: mmapSizeBytes,
        ),
        onExit: exitPort.sendPort,
        debugName: readOnly ? 'sqlite_wal_reader' : 'sqlite_wal_writer',
      );
    } catch (_) {
      readyPort.close();
      exitPort.close();
      rethrow;
    }

    final firstMessage = await readyPort.first;
    readyPort.close();
    if (firstMessage is _WorkerError) {
      await exitDone;
      throw firstMessage.toException();
    }
    final commandPort = firstMessage as SendPort;
    final responsePort = ReceivePort();
    return _IsolateSqliteWorker._(commandPort, responsePort, exitDone);
  }

  Future<List<Map<String, Object?>>> rawQuery(
    String sql,
    List<Object?>? args,
  ) async {
    final result = await _send(
      _SqlRequest(_SqlOpKind.rawQuery, sql: sql, args: args),
    );
    return (result! as List).cast<Map<String, Object?>>();
  }

  Future<int> rawInsert(String sql, List<Object?>? args) async =>
      (await _send(_SqlRequest(_SqlOpKind.rawInsert, sql: sql, args: args)))!
          as int;

  Future<int> rawUpdate(String sql, List<Object?>? args) async =>
      (await _send(_SqlRequest(_SqlOpKind.rawUpdate, sql: sql, args: args)))!
          as int;

  Future<int> rawDelete(String sql, List<Object?>? args) async =>
      (await _send(_SqlRequest(_SqlOpKind.rawDelete, sql: sql, args: args)))!
          as int;

  Future<void> execute(String sql, List<Object?>? args) async {
    await _send(_SqlRequest(_SqlOpKind.execute, sql: sql, args: args));
  }

  Future<int> getVersion() async =>
      (await _send(const _SqlRequest(_SqlOpKind.getVersion)))! as int;

  Future<void> setVersion(int version) async {
    await _send(_SqlRequest(_SqlOpKind.setVersion, intArg: version));
  }

  Future<List<Object?>> executeBatch(
    List<_BatchOp> ops, {
    required bool transactional,
    required bool continueOnError,
    required bool noResult,
  }) async {
    final result = await _send(
      _BatchRequest(
        ops: ops,
        transactional: transactional,
        continueOnError: continueOnError,
        noResult: noResult,
      ),
    );
    return (result! as List).cast<Object?>();
  }

  Future<T> runSync<T>(
    T Function(SyncSqliteDatabase db) action, {
    bool transactional = false,
  }) async {
    final result = await _send(
      _RunSyncRequest(action: action, transactional: transactional),
    );
    return result as T;
  }

  Future<void> close({bool runOptimize = false}) async {
    if (_closed) {
      await _exitDone;
      return;
    }
    _closed = true;
    try {
      await _send(_CloseRequest(runOptimize: runOptimize), allowWhileClosing: true);
    } catch (_) {
      // Worker may already have exited.
    } finally {
      _receivePort.close();
      await _exitDone;
    }
  }

  Future<Object?> _send(Object payload, {bool allowWhileClosing = false}) {
    if (_closed && !allowWhileClosing) {
      return Future<Object?>.error(const DatabaseException('Database is closed'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _inFlight++;
    _sendPort.send(_WorkerEnvelope(id, _receivePort.sendPort, payload));
    return completer.future;
  }

  void _onMessage(Object? message) {
    if (message is! _WorkerResponse) return;
    final completer = _pending.remove(message.id);
    _inFlight--;
    if (completer == null) return;
    if (message.error != null) {
      completer.completeError(message.error!.toException());
    } else {
      completer.complete(message.value);
    }
  }
}

void _sqliteWorkerMain(_WorkerBootstrap init) {
  late final SyncSqliteDatabase db;
  try {
    final raw = sqlite.sqlite3.open(
      init.path,
      mode: init.readOnly
          ? sqlite.OpenMode.readOnly
          : sqlite.OpenMode.readWriteCreate,
    );
    db = SyncSqliteDatabase(raw);
    if (init.readOnly) {
      raw.execute('PRAGMA busy_timeout = 5000');
      raw.execute('PRAGMA query_only = ON');
      raw.execute('PRAGMA temp_store = MEMORY');
      raw.execute('PRAGMA cache_size = -${init.cacheSizeKiB}');
      raw.execute('PRAGMA mmap_size = ${init.mmapSizeBytes}');
    }
  } catch (error) {
    init.replyPort.send(_WorkerError.from(error));
    return;
  }

  final inbox = ReceivePort();
  init.replyPort.send(inbox.sendPort);

  inbox.listen((message) {
    if (message is! _WorkerEnvelope) return;
    final payload = message.payload;
    if (payload is _CloseRequest) {
      try {
        db.close(runOptimize: payload.runOptimize);
        message.replyPort.send(_WorkerResponse.ok(message.id, null));
      } catch (error) {
        message.replyPort.send(
          _WorkerResponse.err(message.id, _WorkerError.from(error)),
        );
      } finally {
        inbox.close();
        Isolate.exit();
      }
    }

    try {
      final Object? result = switch (payload) {
        _SqlRequest(:final kind, :final sql, :final args, :final intArg) =>
          switch (kind) {
            _SqlOpKind.rawQuery => db.rawQuery(sql!, args),
            _SqlOpKind.rawInsert => db.rawInsert(sql!, args),
            _SqlOpKind.rawUpdate => db.rawUpdate(sql!, args),
            _SqlOpKind.rawDelete => db.rawDelete(sql!, args),
            _SqlOpKind.execute => () {
              db.execute(sql!, args);
              return null;
            }(),
            _SqlOpKind.getVersion => db.getVersion(),
            _SqlOpKind.setVersion => () {
              db.setVersion(intArg!);
              return null;
            }(),
          },
        _BatchRequest(
          :final ops,
          :final transactional,
          :final continueOnError,
          :final noResult,
        ) =>
          db._executeBatch(
            ops,
            transactional: transactional,
            continueOnError: continueOnError,
            noResult: noResult,
          ),
        _RunSyncRequest(:final action, :final transactional) =>
          transactional ? db.transaction(action) : action(db),
        _ => throw StateError('Unknown worker payload: $payload'),
      };
      message.replyPort.send(_WorkerResponse.ok(message.id, result));
    } catch (error) {
      message.replyPort.send(
        _WorkerResponse.err(message.id, _WorkerError.from(error)),
      );
    }
  });
}

// ---------------------------------------------------------------------------
// Worker IPC Messages & SQL Helpers
// ---------------------------------------------------------------------------

final class _WorkerBootstrap {
  const _WorkerBootstrap({
    required this.replyPort,
    required this.path,
    required this.readOnly,
    required this.cacheSizeKiB,
    required this.mmapSizeBytes,
  });

  final SendPort replyPort;
  final String path;
  final bool readOnly;
  final int cacheSizeKiB;
  final int mmapSizeBytes;
}

final class _WorkerEnvelope {
  const _WorkerEnvelope(this.id, this.replyPort, this.payload);

  final int id;
  final SendPort replyPort;
  final Object payload;
}

final class _WorkerResponse {
  const _WorkerResponse.ok(this.id, this.value) : error = null;
  const _WorkerResponse.err(this.id, this.error) : value = null;

  final int id;
  final Object? value;
  final _WorkerError? error;
}

final class _WorkerError {
  const _WorkerError({
    required this.message,
    this.isDatabase = false,
    this.isFormat = false,
    this.isState = false,
    this.isArgument = false,
    this.resultCode,
    this.extendedResultCode,
    this.causingStatement,
  });

  factory _WorkerError.from(Object error) {
    if (error is DatabaseException) {
      return _WorkerError(
        message: error.message,
        isDatabase: true,
        resultCode: error.resultCode,
        extendedResultCode: error.extendedResultCode,
        causingStatement: error.causingStatement,
      );
    }
    if (error is sqlite.SqliteException) {
      return _WorkerError(
        message: error.message,
        isDatabase: true,
        resultCode: error.resultCode,
        extendedResultCode: error.extendedResultCode,
        causingStatement: error.causingStatement,
      );
    }
    if (error is FormatException) {
      return _WorkerError(message: error.message, isFormat: true);
    }
    if (error is StateError) {
      return _WorkerError(message: error.message, isState: true);
    }
    if (error is ArgumentError) {
      return _WorkerError(message: error.toString(), isArgument: true);
    }
    return _WorkerError(message: error.toString());
  }

  final String message;
  final bool isDatabase;
  final bool isFormat;
  final bool isState;
  final bool isArgument;
  final int? resultCode;
  final int? extendedResultCode;
  final String? causingStatement;

  Object toException() {
    if (isDatabase) {
      return DatabaseException(
        message,
        resultCode: resultCode,
        extendedResultCode: extendedResultCode,
        causingStatement: causingStatement,
      );
    }
    if (isFormat) return FormatException(message);
    if (isState) return StateError(message);
    if (isArgument) return ArgumentError(message);
    return Exception(message);
  }
}

enum _SqlOpKind {
  rawQuery,
  rawInsert,
  rawUpdate,
  rawDelete,
  execute,
  getVersion,
  setVersion,
}

final class _SqlRequest {
  const _SqlRequest(this.kind, {this.sql, this.args, this.intArg});

  final _SqlOpKind kind;
  final String? sql;
  final List<Object?>? args;
  final int? intArg;
}

enum _BatchOpKind { execute, rawQuery, rawInsert, rawUpdate, rawDelete }

final class _BatchOp {
  const _BatchOp(this.kind, this.sql, this.args);

  final _BatchOpKind kind;
  final String sql;
  final List<Object?>? args;
}

final class _BatchRequest {
  const _BatchRequest({
    required this.ops,
    required this.transactional,
    required this.continueOnError,
    required this.noResult,
  });

  final List<_BatchOp> ops;
  final bool transactional;
  final bool continueOnError;
  final bool noResult;
}

final class _RunSyncRequest {
  const _RunSyncRequest({required this.action, required this.transactional});

  final dynamic Function(SyncSqliteDatabase db) action;
  final bool transactional;
}

final class _CloseRequest {
  const _CloseRequest({required this.runOptimize});

  final bool runOptimize;
}

List<Map<String, Object?>> _materializeResultSet(sqlite.ResultSet resultSet) {
  final rowCount = resultSet.length;
  if (rowCount == 0) return const <Map<String, Object?>>[];
  final columns = resultSet.columnNames;
  final colCount = columns.length;
  final rows = List<Map<String, Object?>>.generate(rowCount, (rowIndex) {
    final source = resultSet.rows[rowIndex];
    final map = <String, Object?>{};
    for (var colIndex = 0; colIndex < colCount; colIndex++) {
      map[columns[colIndex]] = source[colIndex];
    }
    return map;
  }, growable: false);
  return rows;
}

bool _isCacheableSql(String sql) {
  if (sql.length > 4096) return false;
  final trimmed = sql.trim();
  if (trimmed.length < 7) return false;
  // Never cache multi-statement SQL scripts.
  final semicolon = trimmed.indexOf(';');
  if (semicolon != -1 && semicolon != trimmed.length - 1) return false;
  final prefix = trimmed.substring(0, 7).toUpperCase();
  return prefix.startsWith('SELECT ') ||
      prefix.startsWith('INSERT ') ||
      prefix.startsWith('UPDATE ') ||
      prefix.startsWith('DELETE ') ||
      prefix.startsWith('WITH ');
}

bool _shouldInvalidateStatementCache(String sql) {
  final trimmed = sql.trimLeft();
  if (trimmed.length < 4) return false;
  final head = trimmed.substring(0, trimmed.length >= 7 ? 7 : trimmed.length)
      .toUpperCase();
  return head.startsWith('CREATE') ||
      head.startsWith('DROP') ||
      head.startsWith('ALTER') ||
      head.startsWith('ATTACH') ||
      head.startsWith('DETACH') ||
      head.startsWith('VACUUM');
}

String _quoteColumn(String name) {
  if (name.startsWith('"') && name.endsWith('"')) return name;
  return '"${name.replaceAll('"', '""')}"';
}

String _buildSelectSql(
  String table, {
  bool? distinct,
  List<String>? columns,
  String? where,
  String? groupBy,
  String? having,
  String? orderBy,
  int? limit,
  int? offset,
}) {
  final buffer = StringBuffer('SELECT ');
  if (distinct == true) buffer.write('DISTINCT ');
  if (columns == null || columns.isEmpty) {
    buffer.write('*');
  } else {
    buffer.write(columns.join(', '));
  }
  buffer.write(' FROM ');
  buffer.write(table);
  if (where != null && where.isNotEmpty) {
    buffer.write(' WHERE ');
    buffer.write(where);
  }
  if (groupBy != null && groupBy.isNotEmpty) {
    buffer.write(' GROUP BY ');
    buffer.write(groupBy);
  }
  if (having != null && having.isNotEmpty) {
    buffer.write(' HAVING ');
    buffer.write(having);
  }
  if (orderBy != null && orderBy.isNotEmpty) {
    buffer.write(' ORDER BY ');
    buffer.write(orderBy);
  }
  if (limit != null) {
    buffer.write(' LIMIT ');
    buffer.write(limit);
  } else if (offset != null) {
    buffer.write(' LIMIT -1');
  }
  if (offset != null) {
    buffer.write(' OFFSET ');
    buffer.write(offset);
  }
  return buffer.toString();
}

({String sql, List<Object?> args}) _buildInsertSql(
  String table,
  Map<String, Object?> values, {
  ConflictAlgorithm? conflictAlgorithm,
}) {
  final conflict = _conflictClause(conflictAlgorithm);
  if (values.isEmpty) {
    return (
      sql: 'INSERT ${conflict}INTO $table DEFAULT VALUES',
      args: const <Object?>[],
    );
  }
  final columns = <String>[];
  final args = <Object?>[];
  for (final entry in values.entries) {
    columns.add(_quoteColumn(entry.key));
    args.add(entry.value);
  }
  final placeholders = List<String>.filled(args.length, '?').join(', ');
  return (
    sql: 'INSERT ${conflict}INTO $table (${columns.join(', ')}) VALUES ($placeholders)',
    args: args,
  );
}

({String sql, List<Object?> args}) _buildUpdateSql(
  String table,
  Map<String, Object?> values, {
  String? where,
  List<Object?>? whereArgs,
  ConflictAlgorithm? conflictAlgorithm,
}) {
  if (values.isEmpty) {
    throw ArgumentError.value(values, 'values', 'Update values cannot be empty');
  }
  final conflict = _conflictClause(conflictAlgorithm);
  final assignments = <String>[];
  final args = <Object?>[];
  for (final entry in values.entries) {
    assignments.add('${_quoteColumn(entry.key)} = ?');
    args.add(entry.value);
  }
  final buffer = StringBuffer('UPDATE $conflict$table SET ')
    ..write(assignments.join(', '));
  if (where != null && where.isNotEmpty) {
    buffer.write(' WHERE ');
    buffer.write(where);
  }
  if (whereArgs != null && whereArgs.isNotEmpty) {
    args.addAll(whereArgs);
  }
  return (sql: buffer.toString(), args: args);
}

String _buildDeleteSql(String table, {String? where}) {
  if (where == null || where.isEmpty) {
    return 'DELETE FROM $table';
  }
  return 'DELETE FROM $table WHERE $where';
}
