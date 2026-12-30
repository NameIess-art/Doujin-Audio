import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/player/domain/listening_activity.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_listening_activity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/test_helpers.dart';

void main() {
  test('bundled sqlite3 supports FTS5 trigram tokenizer', () async {
    final version = sqlite.sqlite3.version;
    expect(version.versionNumber, greaterThanOrEqualTo(3050000));

    final db = SqliteDatabase.inMemory();
    addTearDown(db.close);
    await db.execute(
      "CREATE VIRTUAL TABLE docs_fts USING fts5(title, tokenize = 'trigram')",
    );
    await db.insert('docs_fts', {'title': '耳かき バイノーラル RJ123456'});
    final hits = await db.rawQuery(
      "SELECT title FROM docs_fts WHERE docs_fts MATCH '\"バイノー\"'",
    );
    expect(hits, hasLength(1));
    expect(hits.single['title'], '耳かき バイノーラル RJ123456');
  });

  test(
    'file-backed WAL pool runs reads in parallel during an open write transaction and releases file handles on close',
    () async {
      final dir = await createTempTestDir('sqlite_wal_pool_');
      final dbPath = p.join(dir.path, 'pooled.db');
      final db = await SqliteDatabase.open(
        dbPath,
        version: 1,
        readPoolSize: 3,
        onConfigure: (database) async {
          await database.rawQuery('PRAGMA busy_timeout = 5000');
          await database.rawQuery('PRAGMA journal_mode = WAL');
          await database.execute('PRAGMA synchronous = NORMAL');
        },
        onCreate: (database, version) async {
          await database.execute(
            'CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL)',
          );
          final batch = database.batch();
          for (var i = 0; i < 200; i++) {
            batch.insert('items', {'id': i, 'label': 'seed-$i'});
          }
          await batch.commit(noResult: true);
        },
      );

      expect(db.hasWalReadPool, isTrue);

      // Hold an open write transaction on the Writer Isolate while running
      // concurrent reads on the Read-Only WAL Worker Pool.
      final writerHolding = Completer<void>();
      final releaseWriter = Completer<void>();
      final writeFuture = db.transaction((txn) async {
        await txn.insert('items', {'id': 999, 'label': 'uncommitted-write'});
        writerHolding.complete();
        await releaseWriter.future;
      });
      await writerHolding.future;

      final concurrentCounts = await Future.wait([
        for (var i = 0; i < 6; i++)
          db.runReadSync((syncDb) {
            final rows = syncDb.rawQuery('SELECT COUNT(*) AS c FROM items');
            return rows.single['c']! as int;
          }),
      ]);
      // All pooled readers see the pre-commit WAL snapshot without blocking
      // behind the open writer transaction.
      expect(concurrentCounts, everyElement(200));
      expect(db.activeReadWorkerCount, greaterThanOrEqualTo(2));

      // Read-only WAL worker must reject write attempts.
      await expectLater(
        db.runRead((reader) => reader.insert('items', {'id': 1000, 'label': 'x'})),
        throwsA(
          isA<DatabaseException>().having(
            (error) => error.isReadOnlyError(),
            'isReadOnlyError',
            isTrue,
          ),
        ),
      );

      releaseWriter.complete();
      await writeFuture;

      // Read-your-own-writes visibility immediately after commit across pool.
      final postCommitCounts = await Future.wait([
        for (var i = 0; i < 6; i++)
          db.runRead((reader) async {
            final rows = await reader.rawQuery('SELECT COUNT(*) AS c FROM items');
            return sqliteFirstIntValue(rows);
          }),
      ]);
      expect(postCommitCounts, everyElement(201));

      // Closing must close all reader workers before the writer so Windows
      // releases every file lock and allows immediate deletion.
      await db.close();
      expect(db.isOpen, isFalse);
      await expectLater(
        db.rawQuery('SELECT 1'),
        throwsA(
          isA<DatabaseException>().having(
            (error) => error.isDatabaseClosedError(),
            'isDatabaseClosedError',
            isTrue,
          ),
        ),
      );
      await File(dbPath).delete();
      expect(await File(dbPath).exists(), isFalse);
    },
  );

  test(
    'AppDatabase end-to-end file-backed WAL pool separates read and write routes cleanly',
    () async {
      final dir = await createTempTestDir('app_db_wal_e2e_');
      final dbFile = p.join(dir.path, AppDatabase.fileName);
      final appDb = AppDatabase.forTest(
        opener: () => SqliteDatabase.open(
          dbFile,
          version: AppDatabase.schemaVersion,
          readPoolSize: 2,
          onConfigure: (db) async {
            await db.rawQuery('PRAGMA busy_timeout = 5000');
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.execute('PRAGMA synchronous = NORMAL');
          },
          onCreate: (db, version) => AppDatabase.createSchemaForTest(db),
        ),
      );
      addTearDown(appDb.close);

      final track = MusicTrack(
        path: p.join(dir.path, 'RJ123456', 'track01.mp3'),
        displayName: 'Track 01',
        groupKey: p.join(dir.path, 'RJ123456'),
        groupTitle: 'RJ123456 Title',
        groupSubtitle: 'Circle',
        isSingle: false,
        duration: const Duration(minutes: 5),
        tags: const ['ear-cleaning', 'whisper'],
      );
      await appDb.commitLibraryBatch(
        tracks: [track],
        entries: [
          LibraryEntryRecord(
            libraryPath: dir.path,
            path: track.path,
            kind: 'track',
            state: 'active',
          ),
        ],
        catalogSettings: const {'test_key': 'test_val'},
      );
      const type = 'library_root_folder';
      await appDb.replaceLibraryWorkIndex([
        LibraryWorkIndexRecord(
          targetType: type,
          targetPath: track.groupKey,
          sourceRoot: dir.path,
          title: track.groupTitle,
          trackCount: 1,
          durationMs: track.duration.inMilliseconds,
          hasSubtitle: false,
          sourceFingerprint: 'wal',
          entries: [
            LibraryWorkEntryRecord(
              sourcePath: track.path,
              relativePath: 'track01.mp3',
              parentPath: '',
              name: track.displayName,
              kind: 'audio',
            ),
          ],
        ),
      ]);
      final (entries, works) = await (
        appDb.loadAllLibraryEntries(),
        appDb.loadLibraryWorkIndexesForTargets([
          (type, track.groupKey),
          (type, 'missing'),
          (type, track.groupKey),
        ]),
      ).wait;
      expect(entries.single.path, track.path);
      expect(works, hasLength(2));
      expect(works.first.entries.single.sourcePath, track.path);
      await appDb.importListeningBatch('batch-1', [
        ListeningDayRecord(
          date: '2026-12-15',
          totalMs: 60000,
          works: [
            ListeningWorkRecord(
              workKey: 'rj:RJ123456',
              track: track,
              milliseconds: 60000,
              lastPlayedAtMs: 1700000000000,
            ),
          ],
        ),
      ]);
      final deviceId = await appDb.ensureCrossPlatformSyncDeviceId(
        () => 'dev-1',
      );
      expect(deviceId, 'dev-1');
      await appDb.writeCollections([
        (
          kind: 'group',
          id: 'g1',
          data: const {'name': 'Favs', 'created': '1700000000000'},
        ),
      ]);

      // Exercise worker-side sync reads & pooled async reads in parallel.
      final results = await Future.wait<Object?>([
        appDb.loadStartupTracks(),
        appDb.loadAllTracks(),
        appDb.loadTracksForRecommendations(),
        appDb.loadTrackDetails([track.path]),
        appDb.loadAllSessions(),
        appDb.loadSessionSummaries(),
        appDb.readCollections(),
        appDb.loadAppSetting('test_key'),
        appDb.countListeningHistory(),
      ]);

      expect((results[0]! as List<MusicTrack>).single.path, track.path);
      expect((results[1]! as List<MusicTrack>).single.tags, track.tags);
      expect((results[2]! as List<MusicTrack>).single.path, track.path);
      expect(
        (results[3]! as Map<String, MusicTrack>)[track.path]?.tags,
        track.tags,
      );
      expect(results[4], isEmpty);
      expect(results[5], isEmpty);
      expect(results[6], hasLength(1));
      expect(results[7], 'test_val');
      expect(results[8], 1);

      final removed = await appDb.removeListeningHistoryEntry('rj:RJ123456');
      expect(removed, isNotNull);
      expect(await appDb.countListeningHistory(), 0);

      final (_, snapshot) = await appDb.exportCrossPlatformSyncSnapshot(
        generateDeviceId: () => 'dev-1',
        interestSettingKeys: const [],
      );
      expect(snapshot, isNotNull);
    },
  );

  test(
    'sync read methods return identical hydrated data on :memory: and file-backed WAL databases',
    () async {
      final dir = await createTempTestDir('app_db_sync_parity_');
      final dbFile = p.join(dir.path, AppDatabase.fileName);

      final memRaw = await SqliteDatabase.open(inMemoryDatabasePath);
      await AppDatabase.createSchemaForTest(memRaw);
      final memDb = AppDatabase.test(memRaw);
      addTearDown(memRaw.close);

      final walDb = AppDatabase.forTest(
        opener: () => SqliteDatabase.open(
          dbFile,
          version: AppDatabase.schemaVersion,
          readPoolSize: 2,
          onConfigure: (db) async {
            await db.rawQuery('PRAGMA busy_timeout = 5000');
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.execute('PRAGMA synchronous = NORMAL');
            await db.execute('PRAGMA foreign_keys = ON');
          },
          onCreate: (db, version) => AppDatabase.createSchemaForTest(db),
        ),
      );
      addTearDown(walDb.close);

      const type = 'library_root_folder';
      final workPath = p.join(dir.path, 'RJ777888');
      final trackPath = p.join(workPath, '01.mp3');
      final track = MusicTrack(
        path: trackPath,
        displayName: 'Track 01',
        groupKey: workPath,
        groupTitle: 'Parity Work',
        groupSubtitle: 'RJ777888',
        isSingle: false,
        duration: const Duration(minutes: 4),
        tags: const ['ear-cleaning', 'whisper'],
        lyricsPath: p.join(workPath, '01.lrc'),
        isFavorite: true,
        lastPlayedPosition: const Duration(seconds: 75),
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(1700001234000),
        remoteMetadataKind: 'asmr.one',
        remoteMetadata: const {'workId': 777888, 'circle': 'ParityCircle'},
      );
      final workRecord = LibraryWorkIndexRecord(
        targetType: type,
        targetPath: workPath,
        sourceRoot: dir.path,
        title: 'Parity Work',
        trackCount: 1,
        durationMs: track.duration.inMilliseconds,
        hasSubtitle: true,
        sourceFingerprint: 'fp-parity',
        entries: [
          LibraryWorkEntryRecord(
            sourcePath: trackPath,
            relativePath: '01.mp3',
            parentPath: '',
            name: '01.mp3',
            kind: 'audio',
            durationMs: track.duration.inMilliseconds,
          ),
        ],
      );
      final detailRecord = AudioDetailRecord(
        targetType: type,
        targetPath: workPath,
        rjCode: 'RJ777888',
        workTitle: 'Parity Work Title',
        circleName: 'ParityCircle',
        voiceActors: const ['VA A', 'VA B'],
        tags: const ['ASMR', 'Binaural'],
        cardCoverSelected: false,
        duration: const Duration(minutes: 4),
        listenStatus: 'listening',
        userRating: 5,
        reviewText: 'Great audio',
        reviewUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1700002000000),
      );
      final asmrWork = AsmrWork(
        id: 777888,
        resources: const [
          AsmrWorkResource(
            source: AsmrCatalogSource.asmrOne,
            id: 777888,
            code: 'RJ777888',
            pageUrl: 'https://asmr.one/work/RJ777888',
          ),
        ],
        title: 'Online Parity Work',
        circleName: 'ParityCircle',
        sourceId: 'RJ777888',
        sourceType: 'asmr',
        sourceUrl: 'https://asmr.one/work/RJ777888',
        coverUrl: 'https://example.com/cover.jpg',
        thumbnailUrl: 'https://example.com/thumb.jpg',
        mainCoverUrl: 'https://example.com/main.jpg',
        releaseDate: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        createDate: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        duration: const Duration(minutes: 10),
        dlCount: 100,
        reviewCount: 10,
        rating: 4.8,
        voiceActors: const ['VA A'],
        tags: const ['Tag1', 'Tag2'],
        hasSubtitle: true,
        isFavorite: true,
      );

      Future<void> seed(AppDatabase appDb) async {
        await appDb.commitLibraryBatch(
          tracks: [track],
          entries: [
            LibraryEntryRecord(
              libraryPath: dir.path,
              path: trackPath,
              kind: 'track',
              state: 'active',
            ),
          ],
          catalogSettings: const {'parity_key': 'parity_val'},
        );
        await appDb.replaceLibraryWorkIndex([workRecord]);
        await appDb.upsertAudioDetailRecord(detailRecord);
        await appDb.writeCollections([
          (
            kind: 'group',
            id: 'g1',
            data: const {'name': 'Favs', 'created': '1700000000000'},
          ),
          (
            kind: 'item',
            id: 'g1:online:777888',
            data: const {
              'group': 'g1',
              'work': 'online:777888',
              'title': 'Online Parity Work',
              'source': 'online',
              'onlineId': '777888',
              'created': '1700000000001',
              'tags': '["Tag1","Tag2"]',
              'voiceActors': '["VA A"]',
              'resources': '[{"source":"asmrOne","id":777888,"code":"RJ777888"}]',
            },
          ),
          (
            kind: 'item',
            id: 'g1:local:1',
            data: const {
              'group': 'g1',
              'work': 'local:1',
              'title': 'Parity Work',
              'source': 'local',
              'created': '1700000000002',
            },
          ),
          (
            kind: 'binding',
            id: 'local:1',
            data: {'path': workPath, 'type': 'libraryRootFolder'},
          ),
        ]);
        await SqliteAsmrRepository(
          database: appDb,
        ).saveWorkList('favorites', [asmrWork]);
        await SqliteListeningActivityRepository(database: appDb).importBatch(
          'parity-batch',
          [
            ListeningDayContribution(
              date: '2026-12-20',
              totalMs: 120000,
              works: [
                ListeningWorkContribution(
                  workKey: 'rj:RJ777888',
                  track: track,
                  milliseconds: 120000,
                  lastPlayedAtMs: 1700001234000,
                ),
              ],
            ),
          ],
        );
      }

      await seed(memDb);
      await seed(walDb);

      Future<Map<String, Object?>> snapshotReads(AppDatabase appDb) async {
        final asmrRepo = SqliteAsmrRepository(database: appDb);
        final listeningRepo = SqliteListeningActivityRepository(
          database: appDb,
        );
        final work = (await appDb.loadLibraryWorkIndex(type, workPath))!;
        final cards = await appDb.loadLibraryWorkCards();
        final targetCards = await appDb.loadLibraryWorkCardsForTargets([
          (type, workPath),
        ]);
        final fullIndexes = await appDb.loadLibraryWorkIndexes();
        final searchIndexes = await appDb.loadLibraryWorkIndexes(
          forSearch: true,
        );
        final details = await appDb.loadAudioDetailRecords([(type, workPath)]);
        final searchDetails = await appDb.loadAudioDetailSearchRecords([
          (type, workPath),
        ]);
        final listeningDetails = await appDb.loadAudioDetailsByListenStatus(
          'listening',
        );
        final collections = await appDb.readCollections();
        final asmrWorks = await asmrRepo.loadWorkList('favorites');
        final history = await listeningRepo.loadHistory();
        final foundTrack = await listeningRepo.findTrack('rj:RJ777888');
        final (rev1, export1) = await appDb.exportCrossPlatformSyncSnapshot(
          generateDeviceId: () => 'dev-parity',
          interestSettingKeys: const [],
        );
        final (_, export2) = await appDb.exportCrossPlatformSyncSnapshot(
          generateDeviceId: () => 'dev-parity',
          interestSettingKeys: const [],
          skipIfRevision: rev1,
        );
        return {
          'workTitle': work.title,
          'workEntryCount': work.entries.length,
          'workDetailRj': work.detail?.rjCode,
          'workFirstTrack': work.firstTrack?.path,
          'cardsCount': cards.length,
          'cardsDetailTags': cards.single.detail?.tags,
          'targetCardsFirstTrack': targetCards.single.firstTrack?.path,
          'fullIndexesDetailVas': fullIndexes.single.detail?.voiceActors,
          'searchIndexesEntries': searchIndexes.single.entries.length,
          'detailsReview': details.single.reviewText,
          'searchDetailsRj': searchDetails.single.rjCode,
          'listeningDetailsRating': listeningDetails.single.userRating,
          'collectionKinds': collections.map((r) => '${r.kind}:${r.id}').toList()
            ..sort(),
          'collectionResources': collections
              .firstWhere((r) => r.id == 'g1:online:777888')
              .data?['resources'],
          'asmrTitle': asmrWorks.single.title,
          'asmrResources': asmrWorks.single.resources
              .map((r) => '${r.source.name}:${r.id}:${r.code}')
              .toList(),
          'asmrVas': asmrWorks.single.voiceActors,
          'asmrTags': asmrWorks.single.tags,
          'historyWorkKey': history.single.workKey,
          'historyTags': history.single.track.tags,
          'historyRemoteMeta': history.single.track.remoteMetadata,
          'historyPosMs': history.single.track.lastPlayedPosition.inMilliseconds,
          'historyFav': history.single.track.isFavorite,
          'foundTrackLyrics': foundTrack?.lyricsPath,
          'exportHasSnapshot': export1 != null,
          'exportSkippedSameRev': export2 == null,
        };
      }

      final memResult = await snapshotReads(memDb);
      final walResult = await snapshotReads(walDb);
      expect(walResult, equals(memResult));
      expect(walResult['exportHasSnapshot'], isTrue);
      expect(walResult['exportSkippedSameRev'], isTrue);
    },
  );

  test(
    'opening a database with a newer schema version throws without downgrading user_version',
    () async {
      final dir = await createTempTestDir('sqlite_downgrade_guard_');
      final dbPath = p.join(dir.path, 'newer.db');
      const newerVersion = AppDatabase.schemaVersion + 5;

      final created = await SqliteDatabase.open(
        dbPath,
        version: newerVersion,
        onCreate: (db, version) async {},
      );
      await created.close();

      await expectLater(
        SqliteDatabase.open(
          dbPath,
          version: AppDatabase.schemaVersion,
          onCreate: (db, version) async {},
        ),
        throwsA(isA<StateError>()),
      );

      final verified = await SqliteDatabase.open(dbPath, readOnly: true);
      addTearDown(verified.close);
      final rows = await verified.rawQuery('PRAGMA user_version');
      expect((rows.single.values.single as num).toInt(), newerVersion);
    },
  );

  test(
    'unexpected SQLite worker termination fails in-flight queries and unblocks close',
    () async {
      final dir = await createTempTestDir('sqlite_worker_crash_');
      final dbPath = p.join(dir.path, 'crash.db');
      final db = await SqliteDatabase.open(
        dbPath,
        version: 1,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE items (id INTEGER PRIMARY KEY)');
        },
      );

      // Warm up worker and trigger an immediate termination.
      await db.insert('items', {'id': 1});
      db.terminateWorkersForTest();

      await expectLater(
        db.rawQuery('SELECT * FROM items'),
        throwsA(isA<DatabaseException>()),
      );

      // Subsequent close() must complete promptly without hanging.
      await db.close().timeout(const Duration(seconds: 5));
    },
  );

  test(
    'unhandled worker isolate error fails pending work and does not deadlock close',
    () async {
      final dir = await createTempTestDir('sqlite_worker_error_');
      final dbPath = p.join(dir.path, 'error.db');
      final db = await SqliteDatabase.open(
        dbPath,
        version: 1,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE items (id INTEGER PRIMARY KEY)');
        },
      );

      await db.insert('items', {'id': 1});
      // Schedule an unhandled asynchronous error inside the worker isolate so
      // errorPort fires before isolate exit.
      await db.runWriteSync(_scheduleUnhandledWorkerError);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await expectLater(
        db.rawQuery('SELECT * FROM items'),
        throwsA(isA<DatabaseException>()),
      );
      await db.close().timeout(const Duration(seconds: 5));
    },
  );
}

void _scheduleUnhandledWorkerError(SyncSqliteDatabase _) {
  Timer.run(() => throw StateError('simulated unhandled worker error'));
}
