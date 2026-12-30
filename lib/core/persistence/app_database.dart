import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../logging/app_log_service.dart';
import '../media/cross_platform_media_identity.dart';
import '../media/music_track.dart';
import '../media/path_matcher.dart';
import 'persistence_records.dart';
import 'sqlite_database.dart';

export 'sqlite_database.dart'
    show
        Batch,
        ConflictAlgorithm,
        Database,
        DatabaseException,
        DatabaseExecutor,
        SqliteBatch,
        SqliteDatabase,
        SqliteExecutor,
        SqliteTransaction,
        SyncSqliteDatabase,
        Transaction,
        inMemoryDatabasePath,
        sqliteFirstIntValue;

part 'app_database_online_subtitles.dart';
part 'app_database_tracks.dart';
part 'app_database_backup.dart';
part 'app_database_sessions.dart';
part 'app_database_audio_details.dart';
part 'app_database_library_entries.dart';
part 'app_database_work_index.dart';
part 'app_database_asmr.dart';
part 'app_database_schema.dart';
part 'app_database_row_codecs.dart';
part 'app_database_listening.dart';
part 'app_database_sync.dart';
part 'app_database_collections.dart';
part 'app_database_diagnostics.dart';

const int _sqliteInClauseBatchSize = 900;

class AppDatabase {
  AppDatabase._({Future<Database> Function()? opener}) : _opener = opener;

  static const int schemaVersion = 33;
  static const String fileName = 'audio_player.db';

  @visibleForTesting
  AppDatabase.test(Database db, {Future<Database> Function()? opener})
    : _db = db,
      _opener = opener;

  @visibleForTesting
  AppDatabase.forTest({Future<Database> Function()? opener}) : _opener = opener;

  static AppDatabase? _instance;
  static AppDatabase get instance => _instance ??= AppDatabase._();

  static String? _configuredDatabasesPath;

  static Future<String> resolveDatabasesPath() async {
    final configured = _configuredDatabasesPath;
    if (configured != null) return configured;
    final supportDir = await getApplicationSupportDirectory();
    // Preserve Android's existing `<appDataDir>/databases` location so upgrades
    // from sqflite open the user's database in place without migration.
    final resolved = Platform.isAndroid
        ? p.join(supportDir.parent.path, 'databases')
        : p.join(supportDir.path, 'databases');
    _configuredDatabasesPath = resolved;
    return resolved;
  }

  @visibleForTesting
  static void setDatabasesPathForTest(String? path) {
    _configuredDatabasesPath = path;
  }

  @visibleForTesting
  static void setInstanceForTest(AppDatabase? database) {
    _instance = database;
  }

  final Future<Database> Function()? _opener;
  Database? _db;
  Future<Database>? _openFuture;
  Future<void>? _closeFuture;
  int _generation = 0;
  final _collectionChanges = StreamController<void>.broadcast();
  final _restoredPlayback = StreamController<Set<String>>.broadcast();
  Stream<Set<String>> get restoredPlayback => _restoredPlayback.stream;
  bool? _hasPortableTimeSegmentLabels;

  Future<Database> get _database async {
    if (_db != null && _closeFuture == null) return _db!;
    return _openDatabase();
  }

  Future<Database> get databaseForTest => _database;

  Future<Database> _open() async {
    if (_opener != null) return _opener();
    final dbPath = await resolveDatabasesPath();
    final db = await SqliteDatabase.open(
      p.join(dbPath, fileName),
      version: schemaVersion,
      readPoolSize: Platform.isWindows ? 3 : 2,
      onConfigure: _onConfigure,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return db;
  }

  Future<void> _onConfigure(Database db) async {
    // Use rawQuery for PRAGMAs that return a result row on Android SQLite.
    await db.rawQuery('PRAGMA busy_timeout = 5000');
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.execute('PRAGMA synchronous = NORMAL');
    await db.execute(
      Platform.isWindows ? 'PRAGMA cache_size = -32768' : 'PRAGMA cache_size = -16384',
    );
    await db.rawQuery(
      Platform.isWindows ? 'PRAGMA mmap_size = 268435456' : 'PRAGMA mmap_size = 67108864',
    );
    await db.execute('PRAGMA temp_store = MEMORY');
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<Database> _openDatabase() async {
    while (true) {
      final pendingClose = _closeFuture;
      if (pendingClose != null) {
        await pendingClose;
      }
      final existing = _db;
      if (existing != null && _closeFuture == null) return existing;

      final generation = _generation;
      final opening = _openFuture ??= _open().then((db) {
        if (generation == _generation && _closeFuture == null) {
          _db = db;
        }
        return db;
      });
      final Database db;
      try {
        db = await opening;
      } finally {
        if (identical(_openFuture, opening)) {
          _openFuture = null;
        }
      }
      if (generation == _generation && identical(_db, db)) {
        return db;
      }
      // close() intervened while _open() was pending; wait for it to finish
      // closing `db` before opening a fresh connection.
      final activeClose = _closeFuture;
      if (activeClose != null) {
        await activeClose;
      }
    }
  }

  Future<T> _runDatabaseWrite<T>(
    Future<T> Function(Database db) operation,
  ) async {
    return operation(await _database);
  }

  Future<T> _runDatabaseRead<T>(
    Future<T> Function(DatabaseExecutor db) operation,
  ) async {
    return (await _database).runRead(operation);
  }

  Future<T> _runDatabaseReadSync<T>(
    T Function(SyncSqliteDatabase db) operation,
  ) async {
    return (await _database).runReadSync(operation);
  }

  Future<T> _runDatabaseWriteSync<T>(
    T Function(SyncSqliteDatabase db) operation, {
    bool transactional = false,
  }) async {
    return (await _database).runWriteSync(
      operation,
      transactional: transactional,
    );
  }

  Future<void> close() async {
    _generation++;
    final pendingClose = _closeFuture;
    if (pendingClose != null) {
      await pendingClose;
    }
    final closing = _closeInternal();
    _closeFuture = closing;
    try {
      await closing;
    } finally {
      if (identical(_closeFuture, closing)) {
        _closeFuture = null;
      }
    }
  }

  Future<void> _closeInternal() async {
    _hasPortableTimeSegmentLabels = null;
    final open = _openFuture;
    if (open != null) {
      try {
        final db = await open;
        if (identical(_db, db)) _db = null;
        if (db.isOpen) await db.close();
      } catch (_) {
        // Failed opens have no open database handle to close.
      } finally {
        if (identical(_openFuture, open)) {
          _openFuture = null;
        }
      }
    }
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  @visibleForTesting
  static Future<void> createSchemaForTest(Database db) async {
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      await _onCreate(db, schemaVersion);
      await db.setVersion(schemaVersion);
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }
  }

  @visibleForTesting
  static Future<void> upgradeSchemaForTest(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    final fkRows = await db.rawQuery('PRAGMA foreign_keys');
    final restoreForeignKeys =
        (fkRows.firstOrNull?.values.first as num?)?.toInt() == 1;
    if (restoreForeignKeys) {
      await db.execute('PRAGMA foreign_keys = OFF');
    }
    try {
      await _onUpgrade(db, oldVersion, newVersion);
    } finally {
      if (restoreForeignKeys) {
        await db.execute('PRAGMA foreign_keys = ON');
      }
    }
  }
}
