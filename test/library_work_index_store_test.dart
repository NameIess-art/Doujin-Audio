import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppDatabase database;
  late SqliteLibraryRepository store;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchemaForTest(db);
    database = AppDatabase.test(db);
    store = SqliteLibraryRepository(database: database);
  });
  tearDown(() => db.close());

  test(
    'prepared directories preserve opaque source IDs, ordering and images',
    () async {
      final target = AudioDetailTarget.libraryRootFolder('content://tree/root');
      final work = _work(
        target,
        entries: const [
          LibraryWorkEntry(
            sourcePath: 'content://document/opaque-2',
            relativePath: 'folder/image.png',
            parentPath: 'folder',
            name: 'image.png',
            kind: LibraryWorkEntryKind.image,
            sizeBytes: 400,
            modifiedAtMs: 123,
            thumbnailPath: '/cache/thumb.jpg',
            displayPath: '/cache/original.png',
            sortOrder: 2,
          ),
          LibraryWorkEntry(
            sourcePath: 'content://document/opaque-1',
            relativePath: 'folder/1.wav',
            parentPath: 'folder',
            name: '1.wav',
            kind: LibraryWorkEntryKind.audio,
            durationMs: 500,
            sortOrder: 1,
          ),
          LibraryWorkEntry(
            sourcePath: 'content://document/folder',
            relativePath: 'folder',
            parentPath: '',
            name: 'folder',
            kind: LibraryWorkEntryKind.folder,
          ),
        ],
      );
      await store.replaceWorkIndex([work]);
      final root = await store.loadWorkDirectory(target);
      expect(root.single.name, 'folder');
      final children = await store.loadWorkDirectory(
        target,
        parentPath: 'folder',
      );
      expect(children.map((entry) => entry.name), ['1.wav', 'image.png']);
      expect(children.first.durationMs, 500);
      expect(children.last.sourcePath, 'content://document/opaque-2');
      expect(children.last.thumbnailPath, '/cache/thumb.jpg');
      expect(children.last.displayPath, '/cache/original.png');
      expect((await store.loadWorkArtifactPaths())[target], [
        '/cache/thumb.jpg',
      ]);
      expect((await store.loadWorkIndex(target))!.entries, hasLength(3));
      expect(
        (await store.loadWorkIndex(target, includeEntries: false))!.entries,
        isEmpty,
      );
      final state = (await store.loadWorkPreparationStates()).single;
      expect(state.generation, 7);
      expect(state.preparationVersion, 1);
      expect(state.sourceFingerprint, 'fingerprint');
      expect(state.detail, isNull);
      expect(state.entries, isEmpty);
    },
  );

  test(
    'page and target batches use live authoritative metadata and track summaries',
    () async {
      final a = AudioDetailTarget.libraryRootFolder(r'C:\Library\a');
      final b = AudioDetailTarget.libraryRootFolder(r'C:\Library\b');
      final track = MusicTrack(
        path: r'C:\Library\a\1.wav',
        displayName: '1',
        groupKey: a.targetPath,
        groupTitle: 'a',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(seconds: 2),
        scannedAt: DateTime.fromMillisecondsSinceEpoch(100),
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(300),
      );
      await store.insertTracks([track]);
      await store.upsert(
        AudioDetail.empty(a).copyWith(
          workTitle: 'Current title',
          voiceActors: ['Actor'],
          tags: ['Tag'],
          userRating: 4,
        ),
      );
      await store.replaceWorkIndex([
        _work(b),
        _work(
          a,
          entries: [
            LibraryWorkEntry(
              sourcePath: track.path,
              relativePath: '1.wav',
              parentPath: '',
              name: '1.wav',
              kind: LibraryWorkEntryKind.audio,
              durationMs: 2000,
            ),
          ],
          detail: AudioDetail.empty(
            a,
          ).copyWith(workTitle: 'Obsolete projection'),
        ),
      ]);
      expect(await store.countWorkCards(), 2);
      final page = await store.loadWorkCards(limit: 1);
      expect(page.single.target, a);
      expect(page.single.detail!.workTitle, 'Current title');
      expect(page.single.detail!.voiceActors, ['Actor']);
      expect(page.single.detail!.tags, ['Tag']);
      expect(page.single.detail!.userRating, 4);
      expect(page.single.firstTrack!.path, track.path);
      expect(page.single.addedAtMs, 100);
      expect(page.single.lastPlayedAtMs, 300);
      expect(page.single.entries, isEmpty);
      final indexes = await store.loadWorkIndexes();
      expect(indexes.map((work) => work.target), [a, b]);
      expect(indexes.first.entries.single.sourcePath, track.path);
      expect(indexes.last.entries, isEmpty);
      expect((await store.loadWorkCards(offset: 1)).single.target, b);
      expect(await store.loadWorkCards(limit: 0), isEmpty);
      final reordered = await store.loadWorkCardsForTargets([
        b,
        a,
        b,
        AudioDetailTarget.libraryRootFolder('/missing'),
      ]);
      expect(reordered.map((work) => work.target), [b, a, b]);
      await store.upsert(
        AudioDetail.empty(a).copyWith(workTitle: 'Edited title'),
      );
      expect(
        (await store.loadWorkCardsForTargets([a])).single.detail!.workTitle,
        'Edited title',
      );
      final caseVariant = AudioDetailTarget.libraryRootFolder(r'c:\library\A');
      expect((await store.loadWorkIndex(caseVariant))!.target, a);
    },
  );

  test(
    'replacement deletes obsolete entries and failure rolls back all works and removals',
    () async {
      final a = AudioDetailTarget.libraryRootFolder('/a');
      final b = AudioDetailTarget.libraryRootFolder('/b');
      final original = _work(
        a,
        entries: const [
          LibraryWorkEntry(
            sourcePath: '/a/old.txt',
            relativePath: 'old.txt',
            parentPath: '',
            name: 'old.txt',
            kind: LibraryWorkEntryKind.text,
          ),
        ],
      );
      await store.replaceWorkIndex([original, _work(b)]);
      const duplicate = LibraryWorkEntry(
        sourcePath: '/a/duplicate.txt',
        relativePath: 'same.txt',
        parentPath: '',
        name: 'same.txt',
        kind: LibraryWorkEntryKind.text,
      );
      final entries = [
        for (var i = 0; i < 400; i++)
          LibraryWorkEntry(
            sourcePath: '/a/$i.txt',
            relativePath: '$i.txt',
            parentPath: '',
            name: '$i.txt',
            kind: LibraryWorkEntryKind.text,
          ),
      ];
      await expectLater(
        store.replaceWorkIndex(
          [
            _work(a, entries: [...entries, duplicate, duplicate]),
          ],
          removedTargets: [b],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await store.countWorkCards(), 2);
      expect((await store.loadWorkDirectory(a)).single.name, 'old.txt');
      var checks = 0;
      final cancellation = StateError('Cancelled during work index write');
      await expectLater(
        store.replaceWorkIndex(
          [_work(a, entries: entries)],
          removedTargets: [b],
          checkCurrent: () {
            if (++checks == 2) throw cancellation;
          },
        ),
        throwsA(same(cancellation)),
      );
      expect(await store.countWorkCards(), 2);
      expect((await store.loadWorkDirectory(a)).single.name, 'old.txt');
      await store.replaceWorkIndex([_work(a)], removedTargets: [b]);
      expect(await store.countWorkCards(), 1);
      expect(await store.loadWorkDirectory(a), isEmpty);
      expect(await store.loadWorkIndex(b), isNull);
      await store.upsert(AudioDetail.empty(a).copyWith(userRating: 5));
      await store.clearWorkIndex();
      expect(await store.countWorkCards(), 0);
      expect((await store.load(a))!.userRating, 5);
    },
  );

  test(
    'v25 migration and old backup restore preserve user data and start unprepared',
    () async {
      final target = AudioDetailTarget.libraryRootFolder('/kept');
      await store.upsert(
        AudioDetail.empty(target).copyWith(userRating: 5, tags: ['kept']),
      );
      await db.execute('DROP TABLE library_work_entries');
      await db.execute('DROP TABLE library_work_index');
      await AppDatabase.upgradeSchemaForTest(db, 25, 26);
      expect(await store.countWorkCards(), 0);
      expect((await store.load(target))!.tags, ['kept']);
      final directory = await createTempTestDir('work_index_restore_');
      final snapshot = await database.createPortableSnapshot(
        '${directory.path}/candidate.db',
      );
      final legacy = await databaseFactoryFfi.openDatabase(snapshot.path);
      await legacy.execute('DROP TABLE library_work_entries');
      await legacy.execute('DROP TABLE library_work_index');
      await legacy.setVersion(25);
      await legacy.close();
      expect(
        await database.validateAndMigrateRestoreCandidate(snapshot.path),
        25,
      );
      final migrated = await databaseFactoryFfi.openDatabase(snapshot.path);
      try {
        final restored = SqliteLibraryRepository(
          database: AppDatabase.test(migrated),
        );
        expect(await migrated.getVersion(), AppDatabase.schemaVersion);
        expect(await restored.countWorkCards(), 0);
        expect((await restored.load(target))!.userRating, 5);
      } finally {
        await migrated.close();
      }
    },
  );
}

LibraryWorkRecord _work(
  AudioDetailTarget target, {
  List<LibraryWorkEntry> entries = const [],
  AudioDetail? detail,
}) => LibraryWorkRecord(
  target: target,
  sourceRoot: target.targetPath,
  title: target.targetPath,
  trackCount: 1,
  durationMs: 2000,
  hasSubtitle: false,
  sourceFingerprint: 'fingerprint',
  generation: 7,
  entries: entries,
  detail: detail,
);
