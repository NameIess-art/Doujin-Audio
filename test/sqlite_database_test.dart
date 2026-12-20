import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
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
}
