import 'dart:io';
import 'dart:convert';

import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/library/application/library_persistence_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:doujin_audio/features/data_support/application/data_backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppDatabase database;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPreferences.init();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchemaForTest(db);
    database = AppDatabase.test(db);
  });

  tearDown(() => db.close());

  test(
    'flush retains snapshot errors until that snapshot is saved successfully',
    () async {
      final service = LibraryService()..watchedLibraries.add('C:/audio');
      final coordinator = LibraryPersistenceCoordinator(
        repository: SqliteLibraryRepository(database: database),
        service: service,
      );
      await db.execute('''
      CREATE TRIGGER reject_catalog BEFORE INSERT ON app_kv_settings
      BEGIN SELECT RAISE(ABORT, 'injected catalog failure'); END;
    ''');

      await expectLater(
        coordinator.saveCatalogLists(),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(coordinator.flush(), throwsA(isA<DatabaseException>()));
      // A different snapshot can succeed without hiding the unsaved catalog.
      await coordinator.saveExclusions();
      await expectLater(coordinator.flush(), throwsA(isA<DatabaseException>()));
      await expectLater(coordinator.flush(), throwsA(isA<DatabaseException>()));
      final exportDirectory = await Directory.systemTemp.createTemp(
        'invariant_export_',
      );
      addTearDown(() => exportDirectory.delete(recursive: true));
      final output = File('${exportDirectory.path}/blocked.dabackup');
      await expectLater(
        DataBackupService(
          database: database,
          beforeExport: coordinator.flush,
        ).exportBackup(output.path),
        throwsA(isA<DatabaseException>()),
      );
      expect(await output.exists(), isFalse);
      expect(await database.loadAppSetting('watched_libraries_v1'), isNull);
      expect(service.watchedLibraries, ['C:/audio']);

      await db.execute('DROP TRIGGER reject_catalog');
      await coordinator.saveCatalogLists();
      await coordinator.flush();
      expect(
        await database.loadAppSetting('watched_libraries_v1'),
        '["C:/audio"]',
      );
    },
  );

  test(
    'rolled back atomic batches do not leave a permanent flush error',
    () async {
      final coordinator = LibraryPersistenceCoordinator(
        repository: SqliteLibraryRepository(database: database),
        service: LibraryService(),
      );
      await db.execute('''
      CREATE TRIGGER reject_track BEFORE INSERT ON tracks
      BEGIN SELECT RAISE(ABORT, 'injected track failure'); END;
    ''');
      await expectLater(
        coordinator.commitLibraryBatch(
          tracks: [
            MusicTrack(
              path: 'C:/audio/a.mp3',
              displayName: 'A',
              groupKey: 'C:/audio',
              groupTitle: 'Audio',
              groupSubtitle: '',
              isSingle: false,
            ),
          ],
          entries: [],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await database.loadAllTracks(), isEmpty);
      await expectLater(coordinator.flush(), completes);
    },
  );

  test(
    'false exclusion saves remain visible until retry or state discard',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = _RejectablePreferences({})..reject = true;
      SharedPreferencesStorePlatform.instance = preferences;
      await AppPreferences.init();
      final service = LibraryService();
      service.excludedLibraryFolders['C:/audio'] = {'C:/audio/hidden'};
      final coordinator = LibraryPersistenceCoordinator(
        repository: SqliteLibraryRepository(database: database),
        service: service,
      );
      await expectLater(coordinator.saveExclusions(), throwsStateError);
      await expectLater(coordinator.flush(), throwsStateError);
      await coordinator.saveCatalogLists();
      await expectLater(coordinator.flush(), throwsStateError);
      preferences.reject = false;
      await coordinator.saveExclusions();
      await expectLater(coordinator.flush(), completes);

      preferences.reject = true;
      service.excludedLibraryTracks['C:/audio'] = {'C:/audio/track.mp3'};
      await expectLater(coordinator.saveExclusions(), throwsStateError);
      // The reset caller discards the failed optimistic snapshot.
      service.excludedLibraryFolders.clear();
      service.excludedLibraryTracks.clear();
      await expectLater(coordinator.prepareForReset(), completes);
      await expectLater(coordinator.flush(), completes);
    },
  );

  test('failed exclusion migration retains its legacy source', () async {
    SharedPreferences.setMockInitialValues({});
    final legacy = jsonEncode({
      'C:/audio': ['C:/audio/hidden'],
    });
    final preferences = _RejectablePreferences({
      'flutter.removed_library_folders_v1': legacy,
    })..reject = true;
    SharedPreferencesStorePlatform.instance = preferences;
    await AppPreferences.init();
    final coordinator = LibraryPersistenceCoordinator(
      repository: SqliteLibraryRepository(database: database),
      service: LibraryService(),
    );
    await expectLater(coordinator.load(), throwsStateError);
    expect(
      (await preferences.getAll())['flutter.removed_library_folders_v1'],
      legacy,
    );
    await expectLater(coordinator.prepareForReset(), completes);
  });

  test('listening batch identity prevents duplicate accounting', () async {
    const day = ListeningDayRecord(
      date: '2026-12-07',
      totalMs: 1000,
      works: [],
    );
    expect(await database.importListeningBatch('audit:1', [day]), isTrue);
    expect(await database.importListeningBatch('audit:1', [day]), isFalse);
    expect((await database.loadListeningDays()).single['milliseconds'], 1000);
  });

  test('database file copy rejects alias before deleting any file', () async {
    final directory = await Directory.systemTemp.createTemp('invariant_alias_');
    addTearDown(() => directory.delete(recursive: true));
    final source = await File(
      '${directory.path}/database.db',
    ).writeAsString('original');
    final wal = await File('${source.path}-wal').writeAsString('wal');
    await expectLater(
      database.backupDatabaseFiles(source: source, destination: source),
      throwsArgumentError,
    );
    expect(await source.readAsString(), 'original');
    expect(await wal.readAsString(), 'wal');
    await expectLater(
      database.replaceDatabaseFile(candidate: source, target: source),
      throwsArgumentError,
    );
    expect(await source.readAsString(), 'original');
    expect(await wal.readAsString(), 'wal');
    await expectLater(
      database.backupDatabaseFiles(source: wal, destination: source),
      throwsArgumentError,
    );
    expect(await source.readAsString(), 'original');
    expect(await wal.readAsString(), 'wal');
    await Directory('${directory.path}/child').create();
    await expectLater(
      database.backupDatabaseFiles(
        source: source,
        destination: File('${directory.path}/child/../database.db'),
      ),
      throwsArgumentError,
    );
    expect(await source.readAsString(), 'original');

    final target = File('${directory.path}/copy.db');
    await database.backupDatabaseFiles(source: source, destination: target);
    expect(await source.readAsString(), 'original');
    expect(await wal.readAsString(), 'wal');
    expect(await target.readAsString(), 'original');
    expect(await File('${target.path}-wal').readAsString(), 'wal');
  });

  test(
    'database replacement preserves a candidate at the fallback path',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'invariant_stage_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final target = await File(
        '${directory.path}/database.db',
      ).writeAsString('old');
      final candidate = await File(
        '${target.path}.restore.part',
      ).writeAsString('new');
      await expectLater(
        database.replaceDatabaseFile(candidate: candidate, target: target),
        throwsArgumentError,
      );
      expect(await target.readAsString(), 'old');
      expect(await candidate.readAsString(), 'new');
    },
  );

  test(
    'database copy preserves a source link pointing to the destination',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'invariant_link_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final target = await File(
        '${directory.path}/database.db',
      ).writeAsString('original');
      final source = Link('${directory.path}/alias.db');
      try {
        await source.create(target.path);
      } on FileSystemException catch (error) {
        if (!Platform.isWindows || error.osError?.errorCode != 1314) rethrow;
        markTestSkipped(
          'Windows does not grant symlink creation to this process',
        );
        return;
      }
      await expectLater(
        database.backupDatabaseFiles(
          source: File(source.path),
          destination: target,
        ),
        throwsArgumentError,
      );
      expect(await target.readAsString(), 'original');
    },
  );
}

class _RejectablePreferences extends InMemorySharedPreferencesStore {
  _RejectablePreferences(super.data) : super.withData();
  bool reject = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (reject) return false;
    return super.setValue(type, key, value);
  }
}
