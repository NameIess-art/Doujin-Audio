import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/features/library/domain/library_entry.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_recommendation_engine.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/core/media/time_segment_label.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_playback_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/test_persistence_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppDatabase appDatabase;
  late TestPersistenceRepository repository;


  setUp(() async {
    db = await SqliteDatabase.open(inMemoryDatabasePath);
    await AppDatabase.createSchemaForTest(db);
    appDatabase = AppDatabase.test(db);
    repository = TestPersistenceRepository(database: appDatabase);
  });

  tearDown(() => db.close());

  test('schema starts from version 28', () {
    expect(AppDatabase.schemaVersion, 31);
  });

  test('v27 backups gain all collection tables without losing data', () async {
    final directory = await createTempTestDir('collections_v27_backup_');
    final file = await appDatabase.createPortableSnapshot(
      '${directory.path}/candidate.db',
    );
    final legacy = await SqliteDatabase.open(file.path);
    for (final name in ['groups', 'items', 'bindings']) {
      await legacy.execute('DROP TABLE work_collection_$name');
    }
    await legacy.setVersion(27);
    await legacy.close();
    expect(await appDatabase.validateAndMigrateRestoreCandidate(file.path), 27);
    final migrated = await SqliteDatabase.open(file.path);
    addTearDown(migrated.close);
    expect(await migrated.getVersion(), AppDatabase.schemaVersion);
    expect(await AppDatabase.test(migrated).readCollections(), isEmpty);
  });

  test('v24 ASMR outbox restores without claiming legacy operations', () async {
    final directory = await createTempTestDir('asmr_v24_backup_');
    final legacy = await SqliteDatabase.open('${directory.path}/candidate.db');
    await AppDatabase.createSchemaForTest(legacy);
    await legacy.execute('DROP INDEX idx_asmr_outbox_account_order');
    await legacy.execute(
      'ALTER TABLE asmr_sync_operations DROP COLUMN account_key',
    );
    await legacy.insert('asmr_sync_operations', {
      'work_id': 10,
      'type': 'favoriteAdd',
      'created_at_ms': 1,
    });
    await legacy.setVersion(24);
    await legacy.close();

    expect(
      await appDatabase.validateAndMigrateRestoreCandidate(legacy.path),
      24,
    );
    final upgraded = await SqliteDatabase.open(legacy.path);
    addTearDown(upgraded.close);
    final restored = SqliteAsmrRepository(database: AppDatabase.test(upgraded));
    expect(await upgraded.getVersion(), AppDatabase.schemaVersion);
    expect(
      (await restored.loadSyncOperations(accountKey: '')).single.workId,
      10,
    );
    expect(await restored.loadSyncOperations(accountKey: 'alice'), isEmpty);
    expect(await restored.loadAccountHistory('alice'), isEmpty);

    final work = _asmrWork(20, 'Playback history');
    await restored.saveHistoryState(
      work: work,
      historyWorkKeys: [work.workKey],
      operation: AsmrSyncOperation(
        type: AsmrSyncOperationType.historyListening,
        workId: 20,
        sourceId: work.sourceId,
        createdAt: DateTime.utc(2026),
      ),
      accountKey: 'alice',
    );
    expect(
      (await restored.loadSyncOperations(accountKey: 'alice')).single.workId,
      20,
    );
    expect(await restored.loadAccountHistory('alice'), [20]);
    expect(await restored.loadAccountHistory('bob'), isEmpty);
    await restored.saveSyncOperations([], accountKey: 'alice');
    expect(await restored.loadSyncOperations(accountKey: 'alice'), isEmpty);
    expect(await restored.loadAccountHistory('alice'), [20]);
    expect((await restored.loadSyncOperations()).single.workId, 10);
  });

  test('clearAsmrTablesForTest removes all ASMR persistence rows', () async {
    final asmrRepo = SqliteAsmrRepository(database: appDatabase);
    await asmrRepo.saveVisibleCategoryNames(const <String>['release']);
    await asmrRepo.saveWorkList('favorites', <AsmrWork>[
      _asmrWork(
        1,
        'Work 1',
        isFavorite: true,
        voiceActors: const ['VA'],
        tags: const ['Tag'],
      ),
    ]);
    await asmrRepo.saveSyncOperations(<AsmrSyncOperation>[
      AsmrSyncOperation(
        type: AsmrSyncOperationType.favoriteAdd,
        workId: 1,
        sourceId: 'RJ000001',
        createdAt: DateTime.utc(2026),
      ),
    ]);

    await asmrRepo.clearForTest();

    expect(await asmrRepo.loadVisibleCategoryNames(), isEmpty);
    expect(await asmrRepo.loadWorkList('favorites'), isEmpty);
    expect(await asmrRepo.loadSyncOperations(), isEmpty);
    for (final table in const <String>[
      'asmr_sync_operations',
      'asmr_visible_categories',
      'asmr_work_lists',
      'asmr_work_tags',
      'asmr_work_voice_actors',
      'asmr_works',
    ]) {
      expect(await db.query(table), isEmpty, reason: table);
    }
  });

  test('v19 queue path indexes keep drive and SAF ancestor matching', () async {
    await _setRestoreSchemaVersion(db, 18);
    final tracks = {
      'windows': r'C:\Music\Work\Disc\01.mp3',
      'sibling': r'C:\Music\Work 2\01.mp3',
      'other-drive': r'D:\Music\Work\01.mp3',
      'saf':
          'content://provider/tree/primary%3A/document/primary%3AAlbum%2F01.mp3',
      'saf-other': 'content://elsewhere/tree/primary%3A::Album/01.mp3',
      'opaque': 'content://provider/opaque/01.mp3',
      'remote': 'https://example.com/album/01.mp3',
    };
    final batch = db.batch();
    for (final entry in tracks.entries) {
      batch.insert('playback_queue_entry_tracks', {
        'session_id': entry.key,
        'entry_id': 'track',
        'track_path': entry.value,
      });
    }
    batch.insert('playback_queue_entries', {
      'session_id': 'work-root',
      'entry_id': 'empty-work',
      'kind': 'work',
      'work_root_path': r'C:\Music\Work',
    });
    await batch.commit(noResult: true);
    await AppDatabase.upgradeSchemaForTest(db, 18, AppDatabase.schemaVersion);
    expect(await appDatabase.findQueuesReferencingPath('c:/Music/WORK'), {
      'windows',
      'work-root',
    });
    expect(
      await appDatabase.findQueuesReferencingPath(
        'content://provider/tree/primary%3A',
      ),
      {'saf'},
    );
    expect(
      await appDatabase.findQueuesReferencingPath('content://provider/opaque'),
      {'opaque'},
    );
    expect(
      await appDatabase.findQueuesReferencingPath('https://example.com/album'),
      isEmpty,
    );
    expect(await appDatabase.findQueuesReferencingPath(tracks['remote']!), {
      'remote',
    });
    final plan = await db.rawQuery(
      'EXPLAIN QUERY PLAN SELECT track_path FROM playback_queue_entry_tracks '
      'WHERE path_match_key >= ? AND path_match_key < ?',
      ['windows:c:/music/work/', 'windows:c:/music/work0'],
    );
    expect(
      plan.single['detail'],
      contains('USING INDEX idx_queue_track_path_match'),
    );
    expect(
      (await db.query(
        'playback_queue_entry_tracks',
        columns: ['track_path'],
      )).map((row) => row['track_path']),
      unorderedEquals(tracks.values),
    );
  });

  test(
    'findQueuesReferencingPath uses index SEARCH instead of SCAN for both tables',
    () async {
      for (final target in [
        r'C:\Music\Work',
        'content://provider/tree/primary%3A',
        'https://example.com/album/01.mp3',
      ]) {
        final (sql, args) = appDatabase.queuePathReferenceQueryForTest(target);
        final plan = await db.rawQuery('EXPLAIN QUERY PLAN $sql', args);
        final details = [for (final row in plan) row['detail']! as String];
        expect(
          details.where((d) => d.contains('SCAN')),
          isEmpty,
          reason: 'Unexpected SCAN for $target: $details',
        );
        expect(
          details.any(
            (d) =>
                d.contains('SEARCH playback_queue_entry_tracks') &&
                d.contains('idx_queue_track_path_match'),
          ),
          isTrue,
          reason: 'Expected track index SEARCH for $target: $details',
        );
        expect(
          details.any(
            (d) =>
                d.contains('SEARCH playback_queue_entries') &&
                d.contains('idx_queue_work_path_match'),
          ),
          isTrue,
          reason: 'Expected work index SEARCH for $target: $details',
        );
      }
    },
  );

  test(
    'configured PRAGMAs match SQLite result-row behavior for execute vs rawQuery',
    () async {
      // Non-returning PRAGMAs must produce 0 rows (safe for db.execute).
      for (final pragma in [
        'PRAGMA synchronous = NORMAL',
        'PRAGMA cache_size = -8192',
        'PRAGMA temp_store = MEMORY',
      ]) {
        expect(await db.rawQuery(pragma), isEmpty, reason: pragma);
      }
      // Result-returning PRAGMAs return a row and therefore require rawQuery.
      expect(await db.rawQuery('PRAGMA busy_timeout = 5000'), isNotEmpty);
      expect(await db.rawQuery('PRAGMA secure_delete = ON'), isNotEmpty);
      expect(await db.rawQuery('PRAGMA journal_mode = MEMORY'), isNotEmpty);
    },
  );

  test(
    'deleteAudioDetailRecords deletes chunked targets across multiple types',
    () async {
      final details = <AudioDetailRecord>[
        for (var i = 0; i < 950; i++)
          AudioDetailRecord(
            targetType: i.isEven ? 'folder' : 'single',
            targetPath: '/music/work_$i',
            rjCode: 'RJ$i',
            workTitle: 'Work $i',
            circleName: 'Circle',
            voiceActors: const ['VA'],
            tags: const ['Tag'],
            cardCoverSelected: false,
          ),
      ];
      await appDatabase.upsertAudioDetailRecords(details);
      await appDatabase.deleteAudioDetailRecords([
        for (var i = 0; i < 940; i++)
          (i.isEven ? 'folder' : 'single', '/music/work_$i'),
      ]);
      final remaining = await db.query('audio_details');
      expect(remaining, hasLength(10));
      expect(await db.query('audio_detail_tags'), hasLength(10));
      expect(await db.query('audio_detail_voice_actors'), hasLength(10));
    },
  );

  test(
    'importListeningBatch and seedListeningHistory batch existing and duplicate keys accurately',
    () async {
      MusicTrack sampleTrack(String name) => MusicTrack(
        path: '/music/$name.mp3',
        displayName: name,
        groupKey: '/music',
        groupTitle: 'Album',
        groupSubtitle: '',
        isSingle: false,
      );

      await appDatabase.seedListeningHistory([
        ListeningWorkRecord(
          workKey: 'work-a',
          track: sampleTrack('seed-a-old'),
          milliseconds: 0,
          lastPlayedAtMs: 100,
        ),
        ListeningWorkRecord(
          workKey: 'work-b',
          track: sampleTrack('seed-b'),
          milliseconds: 0,
          lastPlayedAtMs: 500,
        ),
        ListeningWorkRecord(
          workKey: 'work-a',
          track: sampleTrack('seed-a-newer'),
          milliseconds: 0,
          lastPlayedAtMs: 200,
        ),
      ]);
      // Duplicate seed is ignored.
      await appDatabase.seedListeningHistory([
        ListeningWorkRecord(
          workKey: 'work-c',
          track: sampleTrack('ignored'),
          milliseconds: 0,
          lastPlayedAtMs: 999,
        ),
      ]);

      final seededA = await appDatabase.findListeningTrack('work-a');
      expect(seededA?['legacy_order'], 0);
      expect(seededA?['last_played_at_ms'], 200);
      expect(seededA?['display_name'], 'seed-a-newer');
      expect(await appDatabase.findListeningTrack('work-c'), isNull);

      final firstImported = await appDatabase.importListeningBatch('batch-1', [
        ListeningDayRecord(
          date: '2026-10-20',
          totalMs: 1000,
          works: [
            ListeningWorkRecord(
              workKey: 'work-a',
              track: sampleTrack('batch-a-older'),
              milliseconds: 400,
              lastPlayedAtMs: 150,
            ),
            ListeningWorkRecord(
              workKey: 'work-b',
              track: sampleTrack('batch-b-newer'),
              milliseconds: 600,
              lastPlayedAtMs: 600,
            ),
          ],
        ),
        ListeningDayRecord(
          date: '2026-10-20',
          totalMs: 500,
          works: [
            ListeningWorkRecord(
              workKey: 'work-a',
              track: sampleTrack('batch-a-newest'),
              milliseconds: 500,
              lastPlayedAtMs: 300,
            ),
          ],
        ),
      ]);
      expect(firstImported, isTrue);
      // Duplicate batch ID returns false without modifying totals.
      expect(
        await appDatabase.importListeningBatch('batch-1', const [
          ListeningDayRecord(date: '2026-10-20', totalMs: 9999, works: []),
        ]),
        isFalse,
      );
      // Second batch accumulates existing listening_days and listening_work_days.
      expect(
        await appDatabase.importListeningBatch('batch-2', [
          ListeningDayRecord(
            date: '2026-10-20',
            totalMs: 250,
            works: [
              ListeningWorkRecord(
                workKey: 'work-b',
                track: sampleTrack('batch-b-stale'),
                milliseconds: 250,
                lastPlayedAtMs: 400,
              ),
            ],
          ),
        ]),
        isTrue,
      );

      final days = await appDatabase.loadListeningDays();
      expect(days.single['milliseconds'], 1750);
      final workDays = await db.query(
        'listening_work_days',
        orderBy: 'work_key',
      );
      expect(workDays, [
        {'date': '2026-10-20', 'work_key': 'work-a', 'milliseconds': 900},
        {'date': '2026-10-20', 'work_key': 'work-b', 'milliseconds': 850},
      ]);
      final historyA = await appDatabase.findListeningTrack('work-a');
      expect(historyA?['last_played_at_ms'], 300);
      expect(historyA?['display_name'], 'batch-a-newest');
      expect(historyA?['legacy_order'], 0);
      final historyB = await appDatabase.findListeningTrack('work-b');
      expect(historyB?['last_played_at_ms'], 600);
      expect(historyB?['display_name'], 'batch-b-newer');
    },
  );

  test('empty input fast paths short-circuit cleanly', () async {
    await appDatabase.saveAppSettings(const <String, String>{});
    expect(await appDatabase.loadTrackDetails(const <String>[]), isEmpty);
    expect(
      await appDatabase.loadAudioDetailRecords(const <(String, String)>[]),
      isEmpty,
    );
    expect(
      await appDatabase.findQueuesReferencingPath(r'C:\Music\NonExistent'),
      isEmpty,
    );
  });

  test(
    'v18 and fresh installs use the same history and library index plans',
    () async {
      await _expectV18Indexes(db);
      await _restoreV17Indexes(db);
      for (final (workKey, order) in [('b', 1), ('a', 2), ('c', 1)]) {
        await db.insert('listening_history', {
          'work_key': workKey,
          'track_path': '/library/$workKey.mp3',
          'display_name': workKey,
          'group_key': '/library',
          'group_title': 'Library',
          'group_subtitle': '',
          'last_played_at_ms': 500,
          'legacy_order': order,
        });
      }
      await db.insert('library_entries', {
        'library_path': '/library',
        'path': '/library/track.mp3',
        'kind': 'track',
        'state': 'excluded',
      });
      final historyBefore = await db.query(
        'listening_history',
        orderBy: 'work_key',
      );
      final libraryBefore = await db.query('library_entries');
      await AppDatabase.upgradeSchemaForTest(db, 17, AppDatabase.schemaVersion);
      await _expectV18Indexes(db);
      expect(
        await db.query('listening_history', orderBy: 'work_key'),
        historyBefore,
      );
      expect(await db.query('library_entries'), libraryBefore);
      expect(
        (await db.query(
          'listening_history',
          orderBy: 'last_played_at_ms DESC, legacy_order, work_key',
          limit: 2,
        )).map((row) => row['work_key']),
        ['b', 'c'],
      );
    },
  );

  test(
    'v16 backfills queue summaries and keeps the detached occurrence',
    () async {
      final original = _playbackSession('a');
      final detached = _playbackTrack('detached');
      final queue = original.playbackQueue!;
      final sqlite = SqlitePlaybackRepository(database: appDatabase);
      await sqlite.upsertSession(
        original.withQueue(queue, [detached, ...queue.expandedTracks]),
      );
      final sentinel = (await db.query(
        'playback_queue_entry_tracks',
        where: 'entry_id = ?',
        whereArgs: ['__custom_queue__'],
      )).single;
      await db.insert('playback_queue_entry_tracks', {
        ...sentinel,
        'sort_order': 1,
        'track_path': original.trackPath,
      });
      await db.execute('ALTER TABLE playback_queues DROP COLUMN entry_count');
      await db.execute('ALTER TABLE playback_queues DROP COLUMN track_count');

      await AppDatabase.upgradeSchemaForTest(db, 15, 16);

      final summary = (await sqlite.loadSessionSummaries()).single;
      expect(summary.session.playbackQueue!.entryCount, 1);
      expect(summary.session.playbackQueue!.trackCount, 2);
      expect(summary.session.playbackQueue!.entries, isEmpty);
      expect(summary.requiresQueueLoad, isTrue);
      final stored = (await sqlite.loadSessionQueue('a'))!;
      expect(stored.positionMs, original.positionMs);
      expect(stored.currentQueueIndex, original.currentQueueIndex);
      expect(stored.customQueueTracks!.map((track) => track.path), [
        detached.path,
        original.trackPath,
        original.trackPath,
      ]);
      expect(
        await db.query(
          'playback_queue_entry_tracks',
          where: 'entry_id = ?',
          whereArgs: ['__custom_queue__'],
        ),
        hasLength(1),
      );
    },
  );

  test('summary edits and previews preserve an unloaded queue', () async {
    SharedPreferences.setMockInitialValues({});
    final sqlite = SqlitePlaybackRepository(database: appDatabase);
    final original = _playbackSession('a', speed: 1.25);
    final queue = original.playbackQueue!;
    await sqlite.upsertSession(original);
    final playback = PlaybackFacade.create(databaseRepository: sqlite);
    addTearDown(playback.dispose);
    var recoveryWrites = 0;
    playback.attachPersistenceRuntime(
      trackByPath: (_) => null,
      recordPlaybackProgress: () => true,
      restoreRuntime: (_, {required focusedSessionId}) async {},
      updatePlaybackHistory:
          ({
            required trackPath,
            required position,
            required now,
            required updatePlayedAt,
          }) => null,
      onFocusChanged: (_) {},
      synchronizePausedRecovery: (_) async {
        recoveryWrites++;
      },
    );
    await playback.loadPersistedState();
    final session = playback.sessionById('a')!;
    expect(session.queueLoadingRequired, isTrue);
    expect(recoveryWrites, 0);
    expect(session.currentQueueIndex, 1);
    expect(session.trackForPath(original.trackPath)?.displayName, 'a');
    expect(session.playbackQueue!.entries, isEmpty);
    final previews = await playback.loadQueueEntryPreviews(
      'a',
      start: 0,
      limit: 1,
    );
    expect(previews.single.trackCount, 2);
    expect(previews.single.firstTrack!.path, original.trackPath);

    final before = await _sessionTableRows(db, 'a');
    expect(playback.renamePlaybackQueue('a', 'Renamed'), isTrue);
    expect(playback.setPlaybackQueueColorValue('a', 123), isTrue);
    await playback.flushSessionStatePersistence(sessionId: 'a');
    expect(session.queueLoadingRequired, isTrue);
    expect(recoveryWrites, 0);
    final after = await _sessionTableRows(db, 'a');
    expect(
      after['playback_queue_entry_tracks'],
      before['playback_queue_entry_tracks'],
    );
    expect(after['playback_queue_entries'], before['playback_queue_entries']);
    expect(after['sessions'], before['sessions']);
    expect(after['session_playback_state'], before['session_playback_state']);
    final first = playback.ensureSessionQueueLoaded('a');
    expect(identical(first, playback.ensureSessionQueueLoaded('a')), isTrue);
    expect(await first, isTrue);
    expect(
      session.playbackQueue,
      queue.copyWith(name: 'Renamed', colorValue: 123),
    );
    expect(session.currentQueueIndex, 1);
  });

  test(
    'entry reads keep the queue unloaded and resolve the selected occurrence for editing',
    () async {
      SharedPreferences.setMockInitialValues({});
      final sqlite = SqlitePlaybackRepository(database: appDatabase);
      final track = _playbackTrack('a');
      final first = track.copyWith(
        remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
        remoteMetadata: {'id': 17, 'trackRelativePath': 'first.mp3'},
      );
      final second = track.copyWith(
        remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
        remoteMetadata: {'id': 17, 'trackRelativePath': 'second.mp3'},
      );
      final work = PlaybackQueueEntry(
        id: 'work',
        kind: PlaybackQueueEntryKind.work,
        title: 'Work',
        tracks: [first, second],
        workRootPath: '/playback/作品',
      );
      final empty = PlaybackQueueEntry(
        id: 'empty',
        kind: PlaybackQueueEntryKind.work,
        title: 'Empty',
        tracks: [],
      );
      await sqlite.upsertSession(
        _playbackSession(
          'a',
          queue: PlaybackQueueDefinition(name: 'Queue', entries: [work, empty]),
        ),
      );
      await sqlite.upsertSession(_playbackSession('b'));
      final playback = PlaybackFacade.create(databaseRepository: sqlite);
      addTearDown(playback.dispose);
      await playback.loadPersistedState();
      final session = playback.sessionById('a')!;
      final summary = session.playbackQueue;

      final stored = (await playback.loadQueueEntry('a', 'work'))!;
      expect(stored, work);
      expect(stored.workRootPath, '/playback/作品');
      expect(
        stored.tracks.map(
          (track) => track.remoteMetadata?['trackRelativePath'],
        ),
        ['first.mp3', 'second.mp3'],
      );
      expect(await playback.loadQueueEntry('b', 'work'), isNull);
      expect((await playback.loadQueueEntry('a', 'empty'))!.tracks, isEmpty);
      expect(
        await playback.resolveQueueEntryTracksForEdit('a', stored, [2]),
        isNull,
      );
      expect(session.queueLoadingRequired, isTrue);
      expect(session.playbackQueue!.entries, isEmpty);
      expect(session.playbackQueue, same(summary));

      final selected = (await playback.resolveQueueEntryTracksForEdit(
        'a',
        stored,
        [1],
      ))!;
      final hydrated = session.playbackQueue!.entries.first;
      expect(selected.single, same(hydrated.tracks[1]));
      expect(selected.single, isNot(same(hydrated.tracks[0])));
      final stale = PlaybackQueueEntry(
        id: stored.id,
        title: stored.title,
        kind: stored.kind,
        tracks: stored.tracks.reversed.toList(),
        workRootPath: stored.workRootPath,
      );
      expect(
        await playback.resolveQueueEntryTracksForEdit('a', stale, [1]),
        isNull,
      );
      await playback.removePlaybackQueueEntry('a', work.id, tracks: selected);
      expect(
        session.playbackQueue!.entries.first.tracks.single,
        same(hydrated.tracks[0]),
      );
    },
  );

  test(
    'a failed queue delta rolls back entry order and summary, then retries',
    () async {
      final sqlite = SqlitePlaybackRepository(database: appDatabase);
      final original = _playbackSession('a');
      final queue = original.playbackQueue!;
      final next = original.withQueue(
        queue.copyWith(
          entries: [
            ...queue.entries,
            PlaybackQueueEntry(
              id: 'new_entry',
              kind: PlaybackQueueEntryKind.track,
              title: 'new',
              tracks: [_playbackTrack('new')],
            ),
          ],
        ),
        null,
      );
      await sqlite.upsertSession(original);
      final before = await _sessionTableRows(db, 'a');
      await db.execute('''
      CREATE TRIGGER reject_new_queue_track BEFORE INSERT ON playback_queue_entry_tracks
      WHEN new.entry_id = 'new_entry'
      BEGIN SELECT RAISE(ABORT, 'test write failure'); END
    ''');
      Future<void> apply() => sqlite.upsertSessionDelta(
        next,
        previous: original,
        includeQueue: true,
        includeEffects: false,
      );
      await expectLater(apply(), throwsA(isA<DatabaseException>()));
      expect(await _sessionTableRows(db, 'a'), before);
      await db.execute('DROP TRIGGER reject_new_queue_track');
      await apply();
      final after = await _sessionTableRows(db, 'a');
      expect(
        after['playback_queue_entry_tracks']!.where(
          (row) => row['entry_id'] == queue.entries.single.id,
        ),
        before['playback_queue_entry_tracks'],
      );
      final summary = (await sqlite.loadSessionSummaries()).single;
      expect(summary.session.playbackQueue!.entryCount, 2);
      expect(summary.session.playbackQueue!.trackCount, 3);
    },
  );

  test('version 13 removes only duplicate constraint indexes', () async {
    await repository.seedSessions([_playbackSession('kept')]);
    await appDatabase.saveAppSetting('user_setting', 'keep');
    const redundant = {
      'idx_session_playback_session': 'session_playback_state(session_id)',
      'idx_playback_queue_tracks_entry':
          'playback_queue_entry_tracks(session_id, entry_id, sort_order)',
      'idx_audio_details_target': 'audio_details(target_type, target_path)',
    };
    final freshIndexes = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    )).map((row) => row['name']).toSet();
    expect(freshIndexes.intersection(redundant.keys.toSet()), isEmpty);
    for (final index in redundant.entries) {
      await db.execute('CREATE INDEX ${index.key} ON ${index.value}');
    }
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
    );
    final before = <String, List<Map<String, Object?>>>{
      for (final table in tables)
        table['name']! as String: await db.query(table['name']! as String),
    };

    await AppDatabase.upgradeSchemaForTest(db, 12, 13);

    final indexes = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    )).map((row) => row['name']).toSet();
    expect(indexes, freshIndexes);
    for (final table in before.entries) {
      expect(await db.query(table.key), table.value, reason: table.key);
    }
    for (final query in [
      "SELECT * FROM session_playback_state WHERE session_id = 'kept'",
      "SELECT * FROM playback_queue_entry_tracks "
          "WHERE session_id = 'kept' AND entry_id = 'entry' ORDER BY sort_order",
      "SELECT * FROM audio_details "
          "WHERE target_type = 'track' AND target_path = '/audio/one.mp3'",
    ]) {
      final plan = await db.rawQuery('EXPLAIN QUERY PLAN $query');
      final details = plan.map((row) => row['detail']).join();
      expect(details, contains('sqlite_autoindex_'));
      expect(details, isNot(contains('USE TEMP B-TREE')));
    }
  });

  MusicTrack catalogTrack(
    String trackPath, {
    String name = 'Track',
    DateTime? scannedAt,
    int? fileSizeBytes,
  }) => MusicTrack(
    path: trackPath,
    displayName: name,
    groupKey: '/library',
    groupTitle: 'Library',
    groupSubtitle: '',
    isSingle: false,
    scannedAt: scannedAt,
    fileSizeBytes: fileSizeBytes,
  );

  const originalJson = ' { "workId" : 7, "tree" : [2, 1] } ';
  Future<MusicTrack> seedDeferredTrack(String trackPath) async {
    await appDatabase.upsertTracks([
      catalogTrack(trackPath).copyWith(
        tags: ['second', 'first'],
        remoteMetadataKind: 'asmr.one',
        remoteMetadata: {'workId': 7},
        isFavorite: true,
        manualCoverPath: '/covers/original.jpg',
        lastPlayedPosition: const Duration(seconds: 12),
      ),
    ], scanGeneration: 17);
    await db.update(
      'track_remote_metadata',
      {'remote_metadata_json': originalJson},
      where: 'track_id = (SELECT id FROM tracks WHERE path = ?)',
      whereArgs: [trackPath],
    );
    final startup = (await appDatabase.loadStartupTracks()).singleWhere(
      (track) => track.path == trackPath,
    );
    expect(startup.tags, isEmpty);
    expect(startup.remoteMetadata, isNull);
    return startup;
  }

  Future<void> expectDeferredDetails(String trackPath) async {
    expect(
      await db.query(
        'track_tags',
        columns: ['tag', 'sort_order'],
        where: 'track_id = (SELECT id FROM tracks WHERE path = ?)',
        whereArgs: [trackPath],
        orderBy: 'sort_order',
      ),
      [
        {'tag': 'second', 'sort_order': 0},
        {'tag': 'first', 'sort_order': 1},
      ],
    );
    expect(
      (await db.query(
        'track_remote_metadata',
        where: 'track_id = (SELECT id FROM tracks WHERE path = ?)',
        whereArgs: [trackPath],
      )).single['remote_metadata_json'],
      originalJson,
    );
  }

  test(
    'startup partial writes preserve deferred rows without rewriting them',
    () async {
      const trackPath = '/library/startup.mp3';
      final startup = await seedDeferredTrack(trackPath);
      for (final table in ['track_tags', 'track_remote_metadata']) {
        for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
          await db.execute('''
          CREATE TRIGGER reject_${table}_$operation BEFORE $operation ON $table
          BEGIN SELECT RAISE(ABORT, 'deferred row was rewritten'); END;
        ''');
        }
      }
      await repository.updateTrackDurations({
        trackPath: const Duration(seconds: 40),
      });
      await repository.upsertCatalogTracks([
        catalogTrack(
          trackPath,
          name: 'Rescanned',
          scannedAt: DateTime.fromMillisecondsSinceEpoch(500),
          fileSizeBytes: 123,
        ),
      ]);
      await repository.updateTrackManualCoverPaths({
        trackPath: '/covers/portable.jpg',
      });
      await repository.updateTrackPlaybackHistory([
        startup.copyWith(
          lastPlayedPosition: const Duration(seconds: 30),
          lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
      ]);
      await repository.commitLibraryBatch(
        tracks: [catalogTrack(trackPath)],
        entries: const [],
        catalogSettings: const {},
      );
      await appDatabase.markTracksScanned([
        catalogTrack(trackPath),
      ], generation: 18);
      await repository.updateTrackDurations({
        trackPath: const Duration(seconds: 99),
      });
      await expectDeferredDetails(trackPath);
      final complete = (await repository.loadAllTracks()).single;
      expect(complete.duration, const Duration(seconds: 40));
      expect(complete.isFavorite, isTrue);
      expect(complete.manualCoverPath, '/covers/portable.jpg');
      expect(complete.lastPlayedPosition, const Duration(seconds: 30));
      expect(complete.lastPlayedAt, DateTime.fromMillisecondsSinceEpoch(1000));
      expect((await db.query('tracks')).single['scan_generation'], 18);
    },
  );

  test(
    'authoritative full replacement can explicitly clear deferred details',
    () async {
      const trackPath = '/library/full.mp3';
      await seedDeferredTrack(trackPath);
      await appDatabase.upsertTracks([catalogTrack(trackPath)]);
      final complete = (await appDatabase.loadAllTracks()).single;
      expect(complete.tags, isEmpty);
      expect(complete.remoteMetadata, isNull);
      expect(complete.remoteMetadataKind, isNull);
      expect(await db.query('track_remote_metadata'), isEmpty);
    },
  );

  test('late partial updates cannot resurrect a deleted track', () async {
    const trackPath = '/library/deleted.mp3';
    final startup = await seedDeferredTrack(trackPath);
    await repository.deleteTracks([trackPath]);
    await repository.updateTrackDurations({
      trackPath: const Duration(seconds: 40),
    });
    await repository.updateTrackManualCoverPaths({
      trackPath: '/covers/late.jpg',
    });
    await repository.updateTrackPlaybackHistory([startup]);
    for (final table in [
      'tracks',
      'track_playback_state',
      'track_tags',
      'track_remote_metadata',
    ]) {
      expect(await db.query(table), isEmpty, reason: table);
    }
  });

  test(
    'lightweight rename moves raw deferred rows and durable duration',
    () async {
      const oldPath = '/library/old.mp3';
      const newPath = '/library/new.mp3';
      await seedDeferredTrack(oldPath);
      await repository.upsertLibraryEntries([
        LibraryEntry.track(
          libraryPath: '/library',
          track: catalogTrack(oldPath, name: 'Old'),
          state: LibraryEntryState.excluded,
        ),
      ]);
      await repository.updateTrackDurations({
        oldPath: const Duration(seconds: 40),
      });
      await repository.replaceTrackPaths({
        oldPath: catalogTrack(newPath, name: 'New'),
      });
      await expectDeferredDetails(newPath);
      final renamed = (await repository.loadAllTracks()).single;
      expect(renamed.path, newPath);
      expect(renamed.displayName, 'New');
      expect(renamed.duration, const Duration(seconds: 40));
      expect(renamed.isFavorite, isTrue);
      expect(renamed.lastPlayedPosition, const Duration(seconds: 12));
      expect((await db.query('tracks')).single['scan_generation'], 17);
      final entry = (await repository.loadLibraryEntries('/library')).single;
      expect(entry.path, PathMatcher.normalize(newPath));
      expect(entry.displayName, 'New');
      expect(entry.state, LibraryEntryState.excluded);
    },
  );

  test('rename failure rolls back sources and every deferred table', () async {
    const firstPath = '/library/first.mp3';
    const secondPath = '/library/second.mp3';
    await seedDeferredTrack(firstPath);
    await seedDeferredTrack(secondPath);
    await repository.upsertLibraryEntries([
      LibraryEntry.track(
        libraryPath: '/library',
        track: catalogTrack(firstPath),
        state: LibraryEntryState.active,
      ),
      LibraryEntry.track(
        libraryPath: '/library',
        track: catalogTrack(secondPath),
        state: LibraryEntryState.excluded,
      ),
    ]);
    final tables = [
      'tracks',
      'track_playback_state',
      'track_tags',
      'track_remote_metadata',
      'library_entries',
    ];
    final before = {for (final table in tables) table: await db.query(table)};
    await db.execute('''
      CREATE TRIGGER reject_rename BEFORE UPDATE ON tracks
      WHEN NEW.path = '/library/rejected.mp3'
      BEGIN SELECT RAISE(ABORT, 'rename failed'); END;
    ''');
    await expectLater(
      repository.replaceTrackPaths({
        firstPath: catalogTrack('/library/accepted.mp3'),
        secondPath: catalogTrack('/library/rejected.mp3'),
      }),
      throwsA(isA<DatabaseException>()),
    );
    for (final table in tables) {
      expect(await db.query(table), before[table], reason: table);
    }
  });

  test('batch rename swaps entry paths without losing their states', () async {
    const first = '/library/first.mp3';
    const second = '/library/second.mp3';
    await repository.insertTracks([catalogTrack(first), catalogTrack(second)]);
    await repository.upsertLibraryEntries([
      LibraryEntry.track(
        libraryPath: '/library',
        track: catalogTrack(first),
        state: LibraryEntryState.active,
      ),
      LibraryEntry.track(
        libraryPath: '/library',
        track: catalogTrack(second),
        state: LibraryEntryState.excluded,
      ),
    ]);
    await repository.replaceTrackPaths({
      first: catalogTrack(second),
      second: catalogTrack(first),
    });
    final entries = await repository.loadLibraryEntries('/library');
    expect(
      entries
          .singleWhere((entry) => entry.path == PathMatcher.normalize(first))
          .state,
      LibraryEntryState.excluded,
    );
    expect(
      entries
          .singleWhere((entry) => entry.path == PathMatcher.normalize(second))
          .state,
      LibraryEntryState.active,
    );
  });

  test(
    'rename rejects missing sources and existing destination rows',
    () async {
      const firstPath = '/library/first.mp3';
      const secondPath = '/library/second.mp3';
      await seedDeferredTrack(firstPath);
      await seedDeferredTrack(secondPath);
      await expectLater(
        repository.replaceTrackPaths({firstPath: catalogTrack(secondPath)}),
        throwsStateError,
      );
      await expectLater(
        repository.replaceTrackPaths({
          '/library/missing.mp3': catalogTrack('/library/new.mp3'),
        }),
        throwsStateError,
      );
      expect((await repository.loadAllTracks()).map((track) => track.path), [
        firstPath,
        secondPath,
      ]);
    },
  );

  test('rename rejects equivalent Windows destinations', () async {
    await expectLater(
      repository.replaceTrackPaths({
        '/a.mp3': catalogTrack('C:/Music/曲目.mp3'),
        '/b.mp3': catalogTrack(r'c:\music\曲目.mp3'),
      }),
      throwsArgumentError,
    );
    expect(await db.query('tracks'), isEmpty);
  });

  test(
    'catalog settings failure rolls back tracks, entries and removals',
    () async {
      MusicTrack track(String name) => MusicTrack(
        path: '/audio/$name.mp3',
        displayName: name,
        groupKey: '/audio',
        groupTitle: 'Audio',
        groupSubtitle: '',
        isSingle: false,
      );
      final original = track('original');
      final added = track('added');
      final originalEntry = LibraryEntry.track(
        libraryPath: '/audio',
        track: original,
        state: LibraryEntryState.active,
      );
      await repository.upsertTracks([original]);
      await repository.upsertLibraryEntries([originalEntry]);
      await repository.saveAppSetting('watched_folders_v1', '["/audio"]');
      await db.execute('''
      CREATE TRIGGER reject_catalog_setting BEFORE INSERT ON app_kv_settings
      WHEN NEW.key = 'watched_folders_v1'
      BEGIN SELECT RAISE(ABORT, 'catalog setting failure'); END;
    ''');
      await expectLater(
        repository.commitLibraryBatch(
          tracks: [added],
          entries: [
            LibraryEntry.track(
              libraryPath: '/audio',
              track: added,
              state: LibraryEntryState.active,
            ),
          ],
          removedTrackPaths: [original.path],
          removedEntryPaths: {
            '/audio': [originalEntry.path],
          },
          catalogSettings: {'watched_folders_v1': '["/new"]'},
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect((await repository.loadAllTracks()).map((track) => track.path), [
        original.path,
      ]);
      expect(
        (await repository.loadAllLibraryEntries()).map((entry) => entry.path),
        [PathMatcher.normalize(originalEntry.path)],
      );
      expect(
        await repository.loadAppSetting('watched_folders_v1'),
        '["/audio"]',
      );
    },
  );

  test('late entry failure rolls back earlier catalog track chunks', () async {
    await db.execute('''
      CREATE TRIGGER reject_catalog_entry BEFORE INSERT ON library_entries
      WHEN NEW.path = '${PathMatcher.normalize('/audio/240')}'
      BEGIN SELECT RAISE(ABORT, 'catalog entry failure'); END;
    ''');
    final tracks = List<MusicTrack>.generate(
      241,
      (index) => MusicTrack(
        path: '/audio/$index.mp3',
        displayName: '$index',
        groupKey: '/audio',
        groupTitle: 'Audio',
        groupSubtitle: '',
        isSingle: false,
      ),
    );
    final entries = List<LibraryEntry>.generate(
      241,
      (index) => LibraryEntry.folder(
        libraryPath: '/audio',
        path: '/audio/$index',
        parentPath: '/audio',
        displayName: '$index',
        state: LibraryEntryState.active,
      ),
    );
    await expectLater(
      repository.commitLibraryBatch(
        tracks: tracks,
        entries: entries,
        catalogSettings: {'watched_folders_v1': '["/audio"]'},
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('tracks'), isEmpty);
    expect(await db.query('library_entries'), isEmpty);
    expect(await repository.loadAppSetting('watched_folders_v1'), isNull);
  });

  test('startup and detail reads span multiple path chunks', () async {
    final tracks = List.generate(
      905,
      (i) => MusicTrack(
        path: '/audio/$i.mp3',
        displayName: '$i',
        groupKey: '/audio',
        groupTitle: 'Audio',
        groupSubtitle: '',
        isSingle: false,
        tags: ['tag $i'],
      ),
    );
    await appDatabase.upsertTracks(tracks);
    final paths = tracks.map((track) => track.path).toSet();
    final startup = await appDatabase.loadStartupTracksByPath(paths);
    expect(startup.map((track) => track.path).toSet(), paths);
    expect(startup.every((track) => track.tags.isEmpty), isTrue);
    final details = await appDatabase.loadTrackDetails([...paths, tracks.last.path]);
    expect(details, hasLength(tracks.length));
    for (final track in tracks) {
      expect(details[track.path]!.tags, track.tags);
    }
  });

  test('track chunks roll back together when a later chunk fails', () async {
    await db.execute('''
      CREATE TRIGGER reject_late_track BEFORE INSERT ON tracks
      WHEN NEW.path = '/audio/240.mp3'
      BEGIN SELECT RAISE(ABORT, 'late track failure'); END;
    ''');
    final tracks = List<MusicTrack>.generate(
      241,
      (index) => MusicTrack(
        path: '/audio/$index.mp3',
        displayName: '$index',
        groupKey: '/audio',
        groupTitle: 'Audio',
        groupSubtitle: '',
        isSingle: false,
      ),
    );
    await expectLater(
      repository.upsertTracks(tracks),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('tracks'), isEmpty);
    expect(await db.query('track_playback_state'), isEmpty);
  });

  test('entry chunks roll back together when a later chunk fails', () async {
    await db.execute('''
      CREATE TRIGGER reject_late_entry BEFORE INSERT ON library_entries
      WHEN NEW.path = '${PathMatcher.normalize('/audio/240')}'
      BEGIN SELECT RAISE(ABORT, 'late entry failure'); END;
    ''');
    final entries = List<LibraryEntry>.generate(
      241,
      (index) => LibraryEntry.folder(
        libraryPath: '/audio',
        path: '/audio/$index',
        state: LibraryEntryState.active,
      ),
    );
    await expectLater(
      repository.upsertLibraryEntries(entries),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('library_entries'), isEmpty);
  });

  for (final previousVersion in [9, 10]) {
    test(
      'version $previousVersion migration removes only rebuildable browser caches',
      () async {
        await db.execute('CREATE TABLE browse_snapshots (payload TEXT)');
        await db.insert('browse_snapshots', {'payload': '{"cached":true}'});
        await appDatabase.saveAppSetting(
          'browse_page_state_v1',
          '{"offset":120}',
        );
        await appDatabase.saveAppSetting('user_setting', 'keep');
        await repository.seedSessions([_playbackSession('kept')]);
        await db.insert('asmr_works', {
          'work_key': 'source:asmrOne:72',
          'id': 72,
          'title': 'Favorite work',
        });
        final trackId = await db.insert('tracks', {
          'path': '/audio/one.mp3',
          'display_name': 'One',
          'group_key': '/audio',
          'group_title': 'Audio',
          'group_subtitle': '',
          'manual_cover_path': '/audio/selected.jpg',
          'cover_cache_path': '/support/durable.jpg',
        });
        await db.insert('track_playback_state', {
          'track_id': trackId,
          'last_played_at_ms': 42,
          'is_favorite': 1,
        });
        await AppDatabase.upgradeSchemaForTest(db, previousVersion, 11);
        expect(
          await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE name = 'browse_snapshots'",
          ),
          isEmpty,
        );
        expect(
          await appDatabase.loadAppSetting('browse_page_state_v1'),
          isNull,
        );
        expect(await appDatabase.loadAppSetting('user_setting'), 'keep');
        expect(await db.query('sessions'), hasLength(1));
        expect(await db.query('asmr_works'), hasLength(1));
        expect(
          (await db.query('tracks')).single['manual_cover_path'],
          '/audio/selected.jpg',
        );
        expect(
          (await db.query('tracks')).single['cover_cache_path'],
          '/support/durable.jpg',
        );
        expect(
          (await db.query('track_playback_state')).single['is_favorite'],
          1,
        );
      },
    );
  }

  test(
    'version 9 drops only redundant indexes and preserves all table data',
    () async {
      await repository.seedSessions([_playbackSession('existing')]);
      final trackId = await db.insert('tracks', {
        'path': '/audio/one.mp3',
        'display_name': 'One',
        'group_key': '/audio',
        'group_title': 'Audio',
        'group_subtitle': '',
        'scan_generation': 12,
      });
      await db.insert('track_playback_state', {
        'track_id': trackId,
        'last_played_at_ms': 42,
        'is_favorite': 1,
      });
      await db.insert('audio_details', {
        'target_type': 'track',
        'target_path': '/audio/one.mp3',
        'work_title': 'Kept',
      });
      await db.insert('asmr_works', {
        'work_key': 'source:asmrOne:123',
        'id': 123,
        'title': 'Remote work',
      });
      const redundant = {
        'idx_track_scan_generation': 'tracks(scan_generation)',
        'idx_track_playback_last_played':
            'track_playback_state(last_played_at_ms)',
        'idx_track_playback_favorite': 'track_playback_state(is_favorite)',
      };
      for (final entry in redundant.entries) {
        await db.execute('CREATE INDEX ${entry.key} ON ${entry.value}');
      }
      final schemaBefore = await db.rawQuery(
        "SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name",
      );
      final before = <String, List<Map<String, Object?>>>{};
      for (final table in schemaBefore) {
        final name = table['name']! as String;
        if (name.startsWith('library_search_fts')) continue;
        before[name] = await db.query(name);
      }
      final indexesBefore = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      )).map((row) => row['name']).toSet();

      await AppDatabase.upgradeSchemaForTest(db, 8, 9);

      expect(
        await db.rawQuery(
          "SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name",
        ),
        schemaBefore,
      );
      for (final table in before.entries) {
        expect(await db.query(table.key), table.value, reason: table.key);
      }
      final indexesAfter = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      )).map((row) => row['name']).toSet();
      expect(indexesAfter, indexesBefore.difference(redundant.keys.toSet()));
      for (final query in {
        'SELECT path FROM tracks WHERE scan_generation = 12':
            'idx_tracks_scan_generation',
      }.entries) {
        final plan = await db.rawQuery('EXPLAIN QUERY PLAN ${query.key}');
        expect(plan.map((row) => row['detail']).join(), contains(query.value));
      }
    },
  );

  test(
    'restore candidate rejects a newer SQLite schema without changing it',
    () async {
      final directory = await createTempTestDir('future_database_');
      final candidate = await appDatabase.createPortableSnapshot(
        '${directory.path}/candidate.db',
      );
      final newer = await SqliteDatabase.open(candidate.path);
      await newer.setVersion(AppDatabase.schemaVersion + 1);
      await newer.close();
      final before = await candidate.readAsBytes();
      await expectLater(
        appDatabase.validateAndMigrateRestoreCandidate(candidate.path),
        throwsFormatException,
      );
      expect(await candidate.readAsBytes(), before);
    },
  );

  test(
    'portable backups preserve user settings and playback without browser tables',
    () async {
      const durationSyncKey = 'audio_detail_duration_document_v1';
      final directory = await createTempTestDir('player_backup_');
      await appDatabase.saveAppSetting('user_setting', 'keep');
      await appDatabase.saveAppSetting(durationSyncKey, '{"work":1234}');
      await repository.seedSessions([_playbackSession('kept')]);
      await db.insert('asmr_works', {
        'work_key': 'source:asmrOne:72',
        'id': 72,
        'title': 'Favorite work',
      });
      final candidate = await appDatabase.createPortableSnapshot(
        '${directory.path}/candidate.db',
      );
      final portable = await SqliteDatabase.open(candidate.path);
      final portableAppDatabase = AppDatabase.test(portable);
      expect(await portableAppDatabase.loadAppSetting(durationSyncKey), isNull);
      await portableAppDatabase.saveAppSetting(
        durationSyncKey,
        '{"work":1234}',
      );
      await portable.close();
      await appDatabase.validateAndMigrateRestoreCandidate(candidate.path);
      final restored = await SqliteDatabase.open(candidate.path);
      expect(
        await AppDatabase.test(restored).loadAppSetting(durationSyncKey),
        isNull,
      );
      expect(
        await restored.rawQuery(
          "SELECT name FROM sqlite_master WHERE name = 'browse_snapshots'",
        ),
        isEmpty,
      );
      expect(
        await restored.query(
          'app_kv_settings',
          where: 'key = ?',
          whereArgs: ['user_setting'],
        ),
        [
          {'key': 'user_setting', 'value': 'keep'},
        ],
      );
      expect(await restored.query('sessions'), hasLength(1));
      expect(
        (await restored.query('session_audio_effects')).single,
        containsPair('front_back', -0.6),
      );
      expect(await restored.query('asmr_works'), hasLength(1));
      await restored.close();
    },
  );

  for (final version in [
    1,
    3,
    5,
    7,
    8,
    11,
    12,
    16,
    17,
    18,
    20,
    AppDatabase.schemaVersion,
  ]) {
    test(
      'schema $version restore preserves durable data while migrating',
      () async {
        final directory = await createTempTestDir('legacy_restore_');
        await repository.seedSessions([_playbackSession('kept')]);
        await appDatabase.saveAppSetting('user_setting', 'keep');
        final candidate = await appDatabase.createPortableSnapshot(
          '${directory.path}/candidate.db',
        );
        final legacy = await SqliteDatabase.open(candidate.path);
        await _setRestoreSchemaVersion(legacy, version);
        await legacy.close();

        expect(
          await appDatabase.validateAndMigrateRestoreCandidate(candidate.path),
          version,
        );
        final migrated = await SqliteDatabase.open(candidate.path);
        try {
          expect(await migrated.getVersion(), AppDatabase.schemaVersion);
          if (version == 17) await _expectV18Indexes(migrated);
          expect(await migrated.query('sessions'), hasLength(1));
          final session = (await SqlitePlaybackRepository(
            database: AppDatabase.test(migrated),
          ).loadSessionSummaries()).single.session;
          expect(session.audioEffects.panning, 0.3);
          expect(session.audioEffects.frontBack, version < 17 ? 0.0 : -0.6);
          expect(await migrated.query('session_eq_bands'), [
            {'session_id': 'kept', 'frequency_hz': 1000, 'gain_db': 2.5},
          ]);
          expect(
            await migrated.query('playback_queue_entry_tracks'),
            hasLength(2),
          );
          expect(
            await AppDatabase.test(migrated).loadAppSetting('user_setting'),
            'keep',
          );
        } finally {
          await migrated.close();
        }
      },
    );
  }

  for (final version in [5, 8, 11, 12, AppDatabase.schemaVersion]) {
    for (final defect in [
      'missing EQ table',
      'missing queue tracks table',
      'missing column',
      'missing primary key',
      'missing unique constraint',
    ]) {
      test('schema $version restore rejects $defect before migration', () async {
        final directory = await createTempTestDir('invalid_restore_schema_');
        await repository.seedSessions([_playbackSession('kept')]);
        await appDatabase.saveAppSetting('user_setting', 'keep');
        final sourceSessions = await db.query('sessions');
        final candidate = await appDatabase.createPortableSnapshot(
          '${directory.path}/candidate.db',
        );
        final damaged = await SqliteDatabase.open(candidate.path);
        await _setRestoreSchemaVersion(damaged, version);
        switch (defect) {
          case 'missing EQ table':
            await damaged.execute('DROP TABLE session_eq_bands');
          case 'missing queue tracks table':
            await damaged.execute('DROP TABLE playback_queue_entry_tracks');
          case 'missing column':
            await damaged.execute('ALTER TABLE tracks DROP COLUMN duration_ms');
          case 'missing primary key':
          case 'missing unique constraint':
            final primaryKey = defect == 'missing primary key';
            final table = primaryKey ? 'session_eq_bands' : 'audio_details';
            final schema =
                (await damaged.rawQuery(
                      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                      [table],
                    )).single['sql']!
                    as String;
            await damaged.execute('DROP TABLE $table');
            await damaged.execute(
              schema.replaceFirst(
                primaryKey
                    ? 'PRIMARY KEY(session_id, frequency_hz)'
                    : 'UNIQUE(target_type, target_path)',
                'CHECK(1)',
              ),
            );
        }
        await damaged.close();
        final candidateBefore = await candidate.readAsBytes();

        await expectLater(
          appDatabase.validateAndMigrateRestoreCandidate(candidate.path),
          throwsFormatException,
        );

        expect(await candidate.readAsBytes(), candidateBefore);
        expect(await db.query('sessions'), sourceSessions);
        expect(await appDatabase.loadAppSetting('user_setting'), 'keep');
      });
    }
  }

  test('version 3 migration adds audio detail duration', () async {
    await db.execute('DROP TABLE audio_details');
    await db.execute('''
      CREATE TABLE audio_details (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        card_cover_path TEXT
      )
    ''');

    await AppDatabase.upgradeSchemaForTest(db, 2, 3);

    final columns = await db.rawQuery('PRAGMA table_info(audio_details)');
    expect(columns.map((row) => row['name']), contains('duration_ms'));
  });

  test('version 4 migration marks existing covers as automatic', () async {
    await db.execute('DROP TABLE audio_details');
    await db.execute('''
      CREATE TABLE audio_details (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        card_cover_path TEXT,
        duration_ms INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await AppDatabase.upgradeSchemaForTest(db, 3, 4);

    final columns = await db.rawQuery('PRAGMA table_info(audio_details)');
    expect(columns.map((row) => row['name']), contains('card_cover_selected'));
    final selectedColumn = columns.singleWhere(
      (row) => row['name'] == 'card_cover_selected',
    );
    expect(selectedColumn['dflt_value'], '0');
  });

  test('version 6 migration normalizes lists and removes sync table', () async {
    await db.execute('DROP TABLE audio_details');
    await db.execute('DELETE FROM audio_detail_voice_actors');
    await db.execute('DELETE FROM audio_detail_tags');
    await db.execute('''
      CREATE TABLE audio_details (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        rj_code TEXT NOT NULL DEFAULT '',
        work_title TEXT NOT NULL DEFAULT '',
        circle_name TEXT NOT NULL DEFAULT '',
        voice_actors_json TEXT NOT NULL DEFAULT '[]',
        tags_json TEXT NOT NULL DEFAULT '[]',
        card_cover_path TEXT,
        card_cover_selected INTEGER NOT NULL DEFAULT 0,
        release_date_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        sales_count INTEGER,
        rating REAL,
        created_at_ms INTEGER NOT NULL DEFAULT 0,
        updated_at_ms INTEGER NOT NULL DEFAULT 0,
        UNIQUE(target_type, target_path)
      )
    ''');
    await db.execute('''
      CREATE TABLE audio_detail_backup_sync (
        target_type TEXT NOT NULL,
        target_path TEXT NOT NULL,
        generation INTEGER NOT NULL,
        PRIMARY KEY(target_type, target_path)
      )
    ''');
    await db.insert('audio_details', <String, Object?>{
      'target_type': 'libraryRootFolder',
      'target_path': '/library/work',
      'work_title': 'Kept',
      'voice_actors_json': '["A", "B", "A"]',
      'tags_json': '{broken',
    });

    await AppDatabase.upgradeSchemaForTest(db, 5, 6);

    final columns = await db.rawQuery('PRAGMA table_info(audio_details)');
    expect(
      columns.map((row) => row['name']),
      isNot(contains('voice_actors_json')),
    );
    expect(columns.map((row) => row['name']), isNot(contains('tags_json')));
    final actors = await db.query(
      'audio_detail_voice_actors',
      orderBy: 'sort_order',
    );
    expect(
      actors.map((row) => row['voice_actor']),
      orderedEquals(<String>['A', 'B']),
    );
    expect(await db.query('audio_detail_tags'), isEmpty);
    expect((await db.query('audio_details')).single['work_title'], 'Kept');
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    expect(
      tables.map((row) => row['name']),
      isNot(contains('audio_detail_backup_sync')),
    );
  });

  test('version 7 migration preserves existing sessions', () async {
    await db.execute('DROP TABLE sessions');
    await db.execute('''
      CREATE TABLE sessions (
        id TEXT PRIMARY KEY,
        track_path TEXT NOT NULL,
        loop_mode INTEGER NOT NULL,
        created_at_ms INTEGER,
        updated_at_ms INTEGER,
        last_played_at_ms INTEGER,
        sort_order INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.insert('sessions', <String, Object?>{
      'id': 'existing',
      'track_path': '/tracks/existing.mp3',
      'loop_mode': 0,
    });

    await AppDatabase.upgradeSchemaForTest(db, 6, 7);

    final loaded = (await repository.loadAllSessions()).single;
    expect(loaded.id, 'existing');
    expect(loaded.isTemporary, isFalse);
  });

  test('version 8 removes card retention and preserves session data', () async {
    await repository.seedSessions([
      _playbackSession('a'),
      _playbackSession('b'),
    ]);
    await db.update(
      'sessions',
      {'is_temporary': 1},
      where: 'id = ?',
      whereArgs: ['b'],
    );
    final beforeA = await _sessionTableRows(db, 'a');
    final beforeB = await _sessionTableRows(db, 'b');
    await db.execute(
      'ALTER TABLE sessions ADD COLUMN retain_in_now_playing INTEGER NOT NULL DEFAULT 0',
    );
    await db.update('sessions', {'retain_in_now_playing': 1});

    await AppDatabase.upgradeSchemaForTest(db, 7, 8);

    final columns = await db.rawQuery('PRAGMA table_info(sessions)');
    expect(
      columns.map((row) => row['name']),
      isNot(contains('retain_in_now_playing')),
    );
    expect(await _sessionTableRows(db, 'a'), beforeA);
    expect(await _sessionTableRows(db, 'b'), beforeB);
    final loaded = await repository.loadAllSessions();
    expect(loaded.map((session) => session.isTemporary), [false, true]);
    final indexes = await db.rawQuery('PRAGMA index_list(sessions)');
    expect(
      indexes.map((row) => row['name']),
      contains('idx_sessions_sort_order'),
    );
  });

  test(
    'upgrade ensures all required tables and indexes exist from older versions',
    () async {
      await db.execute('DROP TABLE IF EXISTS library_entries');
      await db.execute('DROP TABLE IF EXISTS playback_queues');
      await db.execute('DROP TABLE IF EXISTS time_segment_labels');

      await AppDatabase.upgradeSchemaForTest(db, 1, AppDatabase.schemaVersion);

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tables.map((row) => row['name'] as String).toSet();
      expect(tableNames, contains('library_entries'));
      expect(tableNames, contains('playback_queues'));
      expect(tableNames, contains('time_segment_labels'));
      expect(tableNames, contains('library_search_fts'));
      expect(tableNames, contains('tracks'));
    },
  );

  test(
    'ASMR work list and outbox roll back together on write failure',
    () async {
      final originalWork = _asmrWork(1, 'Original');
      final replacementWork = _asmrWork(1, 'Replacement');
      final originalOperation = AsmrSyncOperation(
        type: AsmrSyncOperationType.favoriteAdd,
        workId: originalWork.id,
        sourceId: originalWork.sourceId,
        createdAt: DateTime.fromMillisecondsSinceEpoch(1),
      );
      final replacementOperation = AsmrSyncOperation(
        type: AsmrSyncOperationType.favoriteAdd,
        workId: replacementWork.id,
        sourceId: replacementWork.sourceId,
        createdAt: DateTime.fromMillisecondsSinceEpoch(2),
      );
      await repository.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[originalWork],
        historyWorks: const <AsmrWork>[],
        operations: <AsmrSyncOperation>[originalOperation],
      );
      await db.execute('''
      CREATE TRIGGER fail_sync_operation_insert
      BEFORE INSERT ON asmr_sync_operations
      BEGIN
        SELECT RAISE(ABORT, 'forced sync write failure');
      END
    ''');

      await expectLater(
        repository.saveAccountSyncState(
          favoriteWorks: const <AsmrWork>[],
          historyWorks: <AsmrWork>[replacementWork],
          operations: <AsmrSyncOperation>[replacementOperation],
        ),
        throwsA(isA<DatabaseException>()),
      );

      expect(
        (await repository.loadWorkList('favorites')).single.title,
        originalWork.title,
      );
      expect(await repository.loadWorkList('history'), isEmpty);
      expect(
        (await repository.loadSyncOperations()).map(
          (operation) => operation.workId,
        ),
        <int>[originalOperation.workId],
      );
    },
  );

  test('ASMR account state rolls back when history membership fails', () async {
    final original = _asmrWork(1, 'Original', isFavorite: true);
    final replacement = _asmrWork(2, 'Replacement', isFavorite: true);
    final operation = AsmrSyncOperation(
      type: AsmrSyncOperationType.favoriteAdd,
      workId: 1,
      sourceId: original.sourceId,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1),
    );
    await repository.saveAccountSyncState(
      favoriteWorks: <AsmrWork>[original],
      historyWorks: <AsmrWork>[original],
      operations: <AsmrSyncOperation>[operation],
    );
    await db.execute('''
      CREATE TRIGGER fail_history_membership_insert
      BEFORE INSERT ON asmr_work_lists
      WHEN NEW.list_type = 'history'
      BEGIN
        SELECT RAISE(ABORT, 'forced history write failure');
      END
    ''');

    await expectLater(
      repository.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[replacement],
        historyWorks: <AsmrWork>[replacement],
        operations: const <AsmrSyncOperation>[],
      ),
      throwsA(isA<DatabaseException>()),
    );

    expect(
      (await repository.loadWorkList('favorites')).single.title,
      'Original',
    );
    expect((await repository.loadWorkList('history')).single.title, 'Original');
    expect(await repository.loadSyncOperations(), hasLength(1));
  });

  test('ASMR account state writes shared work metadata once', () async {
    final history = _asmrWork(7, 'History metadata', isFavorite: true);
    final favorite = _asmrWork(7, 'Favorite metadata');
    final historyOnly = _asmrWork(8, 'History only', isFavorite: true);

    await repository.saveAccountSyncState(
      favoriteWorks: <AsmrWork>[favorite],
      historyWorks: <AsmrWork>[history, historyOnly],
      operations: const <AsmrSyncOperation>[],
    );

    final reloadedFavorite = (await repository.loadWorkList(
      'favorites',
    )).single;
    final reloadedHistory = await repository.loadWorkList('history');
    expect(reloadedFavorite.title, 'Favorite metadata');
    expect(reloadedHistory.first.title, 'Favorite metadata');
    expect(reloadedFavorite.isFavorite, isTrue);
    expect(reloadedHistory.first.isFavorite, isTrue);
    expect(reloadedHistory.last.isFavorite, isFalse);
  });

  test(
    'ASMR history changes preserve unrelated favorites and outbox rows',
    () async {
      final favorites = [
        for (var id = 1; id <= 1000; id++)
          _asmrWork(
            id,
            'Favorite $id',
            voiceActors: ['Actor $id'],
            tags: ['Tag $id'],
          ),
      ];
      final initialHistory = [
        for (var id = 1001; id < 1060; id++) _asmrWork(id, 'History $id'),
        favorites.first,
      ];
      AsmrSyncOperation operation(
        int id,
        AsmrSyncOperationType type,
        int time,
      ) => AsmrSyncOperation(
        type: type,
        workId: id,
        sourceId: 'RJ$id',
        createdAt: DateTime.fromMillisecondsSinceEpoch(time),
      );
      const listening = AsmrSyncOperationType.historyListening;
      await repository.saveAccountSyncState(
        favoriteWorks: favorites,
        historyWorks: initialHistory,
        operations: [
          operation(2000, listening, 1),
          operation(1, AsmrSyncOperationType.favoriteAdd, 2),
          operation(1001, listening, 3),
        ],
      );
      final untouchedOutbox = await db.query(
        'asmr_sync_operations',
        where: 'work_id != ?',
        whereArgs: [2000],
        orderBy: 'sort_order',
      );
      final retainedHistoryKey = initialHistory.first.workKey;
      // Reject even equivalent rewrites; row content equality would miss the hotspot.
      for (final table in [
        'asmr_works',
        'asmr_work_voice_actors',
        'asmr_work_tags',
        'asmr_work_lists',
        'asmr_sync_operations',
      ]) {
        for (final mutation in ['INSERT', 'UPDATE', 'DELETE']) {
          final row = mutation == 'DELETE' ? 'OLD' : 'NEW';
          final protected = switch (table) {
            'asmr_works' => '$row.id <= 1000',
            'asmr_work_voice_actors' || 'asmr_work_tags' =>
              "CAST(SUBSTR($row.work_id, 8) AS INTEGER) <= 1000",
            'asmr_work_lists' =>
              "$row.list_type = 'favorites' OR "
                  "($row.list_type = 'history' AND $row.work_id = '$retainedHistoryKey')",
            _ => '$row.work_id NOT IN (2000, 2)',
          };
          await db.execute('''
          CREATE TEMP TRIGGER guard_history_${table}_$mutation BEFORE $mutation ON $table
          WHEN $protected
          BEGIN SELECT RAISE(ABORT, 'unrelated ASMR write'); END
        ''');
        }
      }
      final historyIds = [
        2000,
        ...initialHistory.take(59).map((work) => work.id),
      ];
      await repository.saveHistoryState(
        work: _asmrWork(2000, 'New history'),
        historyWorkKeys: historyIds
            .map((id) => _asmrWork(id, '').workKey)
            .toList(),
        operation: operation(2000, listening, 4),
      );
      expect(await repository.loadWorkList('favorites'), hasLength(1000));
      expect(await db.query('asmr_works', where: 'id = 1'), hasLength(1));
      await repository.saveHistoryState(
        work: _asmrWork(2, 'Stale favorite metadata'),
        historyWorkKeys: [
          2,
          ...historyIds.take(59),
        ].map((id) => _asmrWork(id, '').workKey).toList(),
        operation: operation(2, listening, 5),
      );
      final history = await repository.loadWorkList('history');
      expect(history, hasLength(60));
      expect(history.first.title, 'Favorite 2');
      expect(history.first.isFavorite, isTrue);
      expect(history[1].title, 'New history');
      expect(await db.query('asmr_works', where: 'id = 1059'), isEmpty);
      expect(
        await db.query(
          'asmr_sync_operations',
          where: 'work_id NOT IN (2000, 2)',
          orderBy: 'sort_order',
        ),
        untouchedOutbox,
      );
      expect(
        (await repository.loadSyncOperations()).map((item) => item.workId),
        [1, 1001, 2000, 2],
      );
    },
  );

  test(
    'ASMR history transaction rolls back metadata and membership on outbox failure',
    () async {
      final original = _asmrWork(1, 'Original', tags: ['Kept']);
      await repository.saveAccountSyncState(
        favoriteWorks: const [],
        historyWorks: [original],
        operations: const [],
      );
      final tables = [
        'asmr_works',
        'asmr_work_tags',
        'asmr_work_voice_actors',
        'asmr_work_lists',
        'asmr_sync_operations',
      ];
      final before = {for (final table in tables) table: await db.query(table)};
      await db.execute('''
      CREATE TEMP TRIGGER reject_history_outbox BEFORE INSERT ON asmr_sync_operations
      BEGIN SELECT RAISE(ABORT, 'history outbox failure'); END
    ''');
      await expectLater(
        repository.saveHistoryState(
          work: _asmrWork(2, 'Rejected', tags: ['Rejected']),
          historyWorkKeys: ['code:RJ000002'],
          operation: AsmrSyncOperation(
            type: AsmrSyncOperationType.historyListening,
            workId: 2,
            sourceId: 'RJ2',
            createdAt: DateTime.fromMillisecondsSinceEpoch(1),
          ),
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect({
        for (final table in tables) table: await db.query(table),
      }, before);
    },
  );

  test(
    'ASMR favorite batches touch only changed works and favorite operations',
    () async {
      final favorites = [
        for (var id = 1; id <= 1000; id++)
          _asmrWork(
            id,
            'Favorite $id',
            tags: ['Tag $id'],
            voiceActors: ['Actor $id'],
          ),
      ];
      AsmrSyncOperation operation(
        int id,
        AsmrSyncOperationType type,
        int time,
      ) => AsmrSyncOperation(
        type: type,
        workId: id,
        sourceId: 'RJ$id',
        createdAt: DateTime.fromMillisecondsSinceEpoch(time),
      );
      const add = AsmrSyncOperationType.favoriteAdd;
      const remove = AsmrSyncOperationType.favoriteRemove;
      const listening = AsmrSyncOperationType.historyListening;
      await repository.saveAccountSyncState(
        favoriteWorks: favorites,
        historyWorks: [favorites.first, _asmrWork(1001, 'History only')],
        operations: [
          operation(1, add, 1),
          operation(1, listening, 2),
          operation(1001, listening, 3),
          operation(9000, add, 4),
        ],
      );
      final untouchedOutbox = await db.query(
        'asmr_sync_operations',
        where: 'work_id NOT IN (1, 2, 2000, 2001)',
        orderBy: 'sort_order',
      );
      for (final table in [
        'asmr_works',
        'asmr_work_voice_actors',
        'asmr_work_tags',
        'asmr_work_lists',
        'asmr_sync_operations',
      ]) {
        for (final mutation in ['INSERT', 'UPDATE', 'DELETE']) {
          final row = mutation == 'DELETE' ? 'OLD' : 'NEW';
          final protected = switch (table) {
            'asmr_works' => '$row.id NOT IN (1, 2, 2000, 2001)',
            'asmr_work_lists' =>
              "$row.list_type = 'history' OR $row.work_id NOT IN ('code:RJ000001', 'code:RJ000002', 'code:RJ002000', 'code:RJ002001')",
            'asmr_sync_operations' =>
              "$row.type = 'historyListening' OR $row.work_id NOT IN (1, 2, 2000, 2001)",
            _ =>
              "$row.work_id NOT IN ('code:RJ000001', 'code:RJ000002', 'code:RJ002000', 'code:RJ002001')",
          };
          await db.execute('''
        CREATE TEMP TRIGGER guard_favorites_${table}_$mutation BEFORE $mutation ON $table
        WHEN $protected
        BEGIN SELECT RAISE(ABORT, 'unrelated favorite write'); END
      ''');
        }
      }
      await repository.saveFavoriteState(
        works: favorites.take(2).toList(),
        favorite: false,
        operations: [operation(1, remove, 5), operation(2, remove, 6)],
      );
      expect(await repository.loadWorkList('favorites'), hasLength(998));
      final history = await repository.loadWorkList('history');
      expect(history.first.title, 'Favorite 1');
      expect(history.first.tags, ['Tag 1']);
      expect(history.first.isFavorite, isFalse);
      expect(history.last.title, 'History only');
      expect(await db.query('asmr_works', where: 'id = 2'), isEmpty);
      expect(
        await db.query('asmr_work_tags', where: "work_id = 'code:RJ000002'"),
        isEmpty,
      );
      await repository.saveFavoriteState(
        works: [_asmrWork(2000, 'First'), _asmrWork(2001, 'Second')],
        favorite: true,
        operations: [operation(2000, add, 7), operation(2001, add, 8)],
      );
      expect(
        (await repository.loadWorkList(
          'favorites',
        )).take(3).map((work) => work.id),
        [2001, 2000, 3],
      );
      expect(
        await db.query(
          'asmr_sync_operations',
          where: 'work_id NOT IN (1, 2, 2000, 2001)',
          orderBy: 'sort_order',
        ),
        untouchedOutbox,
      );
      expect(
        (await repository.loadSyncOperations()).map(
          (item) => '${item.workId}:${item.type.name}',
        ),
        [
          '1:historyListening',
          '1001:historyListening',
          '9000:favoriteAdd',
          '1:favoriteRemove',
          '2:favoriteRemove',
          '2000:favoriteAdd',
          '2001:favoriteAdd',
        ],
      );
    },
  );

  for (final favorite in [false, true]) {
    test(
      'ASMR ${favorite ? 'adding' : 'removing'} favorite batch rolls back every row on late outbox failure',
      () async {
        final originals = [
          _asmrWork(1, 'First', tags: ['Kept']),
          _asmrWork(2, 'Second'),
        ];
        await repository.saveAccountSyncState(
          favoriteWorks: originals,
          historyWorks: [originals.first],
          operations: [
            AsmrSyncOperation(
              type: AsmrSyncOperationType.favoriteAdd,
              workId: 1,
              sourceId: 'RJ1',
              createdAt: DateTime.fromMillisecondsSinceEpoch(1),
            ),
          ],
        );
        final tables = [
          'asmr_works',
          'asmr_work_tags',
          'asmr_work_voice_actors',
          'asmr_work_lists',
          'asmr_sync_operations',
        ];
        final before = {
          for (final table in tables) table: await db.query(table),
        };
        final changed = favorite
            ? [_asmrWork(3, 'Third'), _asmrWork(4, 'Fourth')]
            : originals;
        final operations = [
          for (final work in changed)
            AsmrSyncOperation(
              type: favorite
                  ? AsmrSyncOperationType.favoriteAdd
                  : AsmrSyncOperationType.favoriteRemove,
              workId: work.id,
              sourceId: work.sourceId,
              createdAt: DateTime.fromMillisecondsSinceEpoch(2),
            ),
        ];
        await db.execute('''
      CREATE TEMP TRIGGER reject_favorite_outbox BEFORE INSERT ON asmr_sync_operations
      WHEN NEW.work_id = ${changed.last.id}
      BEGIN SELECT RAISE(ABORT, 'late favorite outbox failure'); END
    ''');
        await expectLater(
          repository.saveFavoriteState(
            works: changed,
            favorite: favorite,
            operations: operations,
          ),
          throwsA(isA<DatabaseException>()),
        );
        expect({
          for (final table in tables) table: await db.query(table),
        }, before);
        await db.execute('DROP TRIGGER reject_favorite_outbox');
        await repository.saveFavoriteState(
          works: changed,
          favorite: favorite,
          operations: operations,
        );
        expect(
          (await repository.loadWorkList('favorites')).map((work) => work.id),
          favorite ? [4, 3, 1, 2] : <int>[],
        );
        expect(
          (await repository.loadWorkList('history')).single.isFavorite,
          favorite,
        );
      },
    );
  }

  test(
    'ASMR favorite removal handles a batch above the SQLite variable limit',
    () async {
      final works = [
        for (var id = 1; id <= 2000; id++) _asmrWork(id, 'Work $id'),
      ];
      await repository.saveAccountSyncState(
        favoriteWorks: works,
        historyWorks: [works.first],
        operations: [],
      );
      await repository.saveFavoriteState(
        works: works,
        favorite: false,
        operations: [
          for (final work in works)
            AsmrSyncOperation(
              type: AsmrSyncOperationType.favoriteRemove,
              workId: work.id,
              sourceId: work.sourceId,
              createdAt: DateTime.fromMillisecondsSinceEpoch(work.id),
            ),
        ],
      );
      expect(await repository.loadWorkList('favorites'), isEmpty);
      expect(await db.query('asmr_works'), hasLength(1));
      expect((await repository.loadWorkList('history')).single.id, 1);
      expect(await repository.loadSyncOperations(), hasLength(2000));
    },
  );

  test('ASMR account state removes only unreferenced work metadata', () async {
    final initialHistory = List<AsmrWork>.generate(
      61,
      (index) => _asmrWork(
        index + 1,
        'Work ${index + 1}',
        voiceActors: <String>['Actor ${index + 1}'],
        tags: <String>['Tag ${index + 1}'],
      ),
    );
    final favorite = initialHistory[1];
    await repository.saveAccountSyncState(
      favoriteWorks: <AsmrWork>[favorite],
      historyWorks: initialHistory,
      operations: const <AsmrSyncOperation>[],
    );

    final retainedHistory = <AsmrWork>[
      ...initialHistory.skip(2),
      _asmrWork(62, 'Work 62'),
    ];
    await repository.saveAccountSyncState(
      favoriteWorks: <AsmrWork>[favorite],
      historyWorks: retainedHistory,
      operations: const <AsmrSyncOperation>[],
    );

    expect(await db.query('asmr_works', where: 'id = 1'), isEmpty);
    expect(
      await db.query(
        'asmr_work_voice_actors',
        where: "work_id = 'code:RJ000001'",
      ),
      isEmpty,
    );
    expect(
      await db.query('asmr_work_tags', where: "work_id = 'code:RJ000001'"),
      isEmpty,
    );
    expect(await db.query('asmr_works', where: 'id = 2'), hasLength(1));
    expect(
      await db.query(
        'asmr_work_voice_actors',
        where: "work_id = 'code:RJ000002'",
      ),
      hasLength(1),
    );
    expect(
      await db.query('asmr_work_tags', where: "work_id = 'code:RJ000002'"),
      hasLength(1),
    );
    expect(await repository.loadWorkList('history'), hasLength(60));
  });

  test('ASMR orphan cleanup retains pending remove operation', () async {
    final work = _asmrWork(
      9,
      'Removed work',
      voiceActors: const <String>['Actor'],
      tags: const <String>['Tag'],
    );
    final operation = AsmrSyncOperation(
      type: AsmrSyncOperationType.favoriteRemove,
      workId: work.id,
      sourceId: work.sourceId,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1),
    );
    await repository.saveWorkList('favorites', <AsmrWork>[work]);
    await repository.saveSyncOperations(<AsmrSyncOperation>[operation]);
    await repository.saveWorkList('favorites', const <AsmrWork>[]);

    expect(await db.query('asmr_works'), isEmpty);
    expect(await db.query('asmr_work_voice_actors'), isEmpty);
    expect(await db.query('asmr_work_tags'), isEmpty);
    expect((await repository.loadSyncOperations()).single.workId, work.id);
  });

  test(
    'ASMR orphan cleanup failure rolls back the whole account state',
    () async {
      final original = _asmrWork(1, 'Original', tags: const <String>['Kept']);
      final stale = _asmrWork(
        2,
        'Stale',
        voiceActors: const <String>['Actor'],
        tags: const <String>['Trigger'],
      );
      final originalOperation = AsmrSyncOperation(
        type: AsmrSyncOperationType.favoriteAdd,
        workId: original.id,
        sourceId: original.sourceId,
        createdAt: DateTime.fromMillisecondsSinceEpoch(1),
      );
      await repository.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[original],
        historyWorks: <AsmrWork>[stale],
        operations: <AsmrSyncOperation>[originalOperation],
      );
      await db.execute('''
      CREATE TRIGGER fail_orphan_tag_delete
      BEFORE DELETE ON asmr_work_tags
      WHEN OLD.work_id = 'code:RJ000002'
      BEGIN
        SELECT RAISE(ABORT, 'forced orphan cleanup failure');
      END
    ''');

      await expectLater(
        repository.saveAccountSyncState(
          favoriteWorks: <AsmrWork>[_asmrWork(1, 'Replacement')],
          historyWorks: const <AsmrWork>[],
          operations: const <AsmrSyncOperation>[],
        ),
        throwsA(isA<DatabaseException>()),
      );

      expect(
        (await repository.loadWorkList('favorites')).single.title,
        'Original',
      );
      expect((await repository.loadWorkList('history')).single.title, 'Stale');
      expect(
        await db.query(
          'asmr_work_voice_actors',
          where: "work_id = 'code:RJ000002'",
        ),
        hasLength(1),
      );
      expect(
        await db.query('asmr_work_tags', where: "work_id = 'code:RJ000002'"),
        hasLength(1),
      );
      expect(await repository.loadSyncOperations(), hasLength(1));
    },
  );

  test(
    'saveAllTracks and loadAllTracks round-trip the music library',
    () async {
      final tracks = <MusicTrack>[
        MusicTrack(
          path: '/library/a.mp3',
          displayName: 'A',
          groupKey: '/library',
          groupTitle: 'Library',
          groupSubtitle: '2 tracks',
          isSingle: false,
          scannedAt: DateTime.fromMillisecondsSinceEpoch(1000),
          fileSizeBytes: 1024,
          modifiedAt: DateTime.fromMillisecondsSinceEpoch(2000),
          lastPlayedPosition: const Duration(seconds: 12),
          lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(3000),
          isFavorite: true,
          tags: <String>['asmr', 'sleep'],
          coverCachePath: '/cache/cover.jpg',
          lyricsPath: '/lyrics/a.lrc',
          remoteCoverUrl: 'https://example.com/a-cover.jpg',
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: const <String, Object?>{
            'trackRelativePath': 'disc1/a.mp3',
            'playbackUrls': <String>['https://example.com/a.mp3'],
          },
        ),
        MusicTrack(
          path: 'content://media/external/audio/media/42',
          displayName: 'Content Track',
          groupKey: 'content://media',
          groupTitle: 'Imported',
          groupSubtitle: '1 track',
          isSingle: true,
          isVideo: true,
        ),
      ];

      await appDatabase.saveAllTracks(tracks);

      final loaded = await appDatabase.loadAllTracks();
      expect(loaded.map((track) => track.toJson()), [
        tracks[0].toJson(),
        tracks[1].toJson(),
      ]);
    },
  );

  test('track metadata columns persist scan and library metadata', () async {
    final track = MusicTrack(
      path: '/library/meta.flac',
      displayName: 'Meta',
      groupKey: '/library',
      groupTitle: 'Library',
      groupSubtitle: '1 track',
      isSingle: false,
      isVideo: true,
      scannedAt: DateTime.fromMillisecondsSinceEpoch(4000),
      fileSizeBytes: 4096,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(5000),
      lastPlayedPosition: const Duration(minutes: 5),
      lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(6000),
      isFavorite: true,
      tags: const <String>['focus'],
      coverCachePath: '/cache/meta.png',
      lyricsPath: '/lyrics/meta.srt',
      remoteCoverUrl: 'https://example.com/meta-cover.jpg',
      remoteMetadataKind: 'asmr.one',
      remoteMetadata: const <String, Object?>{
        'workId': 123,
        'trackRelativePath': 'meta.flac',
      },
    );

    await appDatabase.insertTracks([track]);

    final loaded = await appDatabase.loadAllTracks();
    expect(loaded.single.toJson(), track.toJson());
  });

  test(
    'recommendation reads retain ranking inputs without track details',
    () async {
      final track = MusicTrack(
        path: r'E:\音频 库\RJ000042\track.mp3',
        displayName: 'RJ000043 track',
        groupKey: 'work',
        groupTitle: 'Dream Circle',
        groupSubtitle: 'RJ000044',
        isSingle: false,
        tags: const ['sleep', 'whisper'],
        lastPlayedPosition: const Duration(seconds: 42),
        coverCachePath: '/cache/cover.jpg',
        duration: const Duration(hours: 1),
        remoteMetadataKind: 'asmr.one',
        remoteMetadata: const {
          'id': 45,
          'circleName': 'Remote Circle',
          'sourceId': 'RJ000046',
          'tags': [
            'relax',
            {'name': 'rain'},
          ],
          'voiceActors': ['Mika'],
          'vas': [
            {'name': 'Yuki'},
          ],
          'children': [
            {'title': 'Unused remote track tree'},
          ],
          'playbackUrls': ['https://example.test/track.mp3'],
        },
      );
      await appDatabase.saveAllTracks([track]);

      // The recommendation adapter must also use the slim read.
      final loaded = (await SqliteAsmrRepository(
        database: appDatabase,
      ).loadTracksForRecommendations()).single;
      expect(loaded.path, track.path);
      expect(loaded.displayName, track.displayName);
      expect(loaded.groupKey, track.groupKey);
      expect(loaded.groupTitle, track.groupTitle);
      expect(loaded.groupSubtitle, track.groupSubtitle);
      expect(loaded.isSingle, track.isSingle);
      expect(loaded.tags, track.tags);
      expect(loaded.remoteMetadata, {
        for (final key in [
          'id',
          'circleName',
          'sourceId',
          'tags',
          'voiceActors',
          'vas',
        ])
          key: track.remoteMetadata![key],
      });
      expect(loaded.lastPlayedPosition, Duration.zero);
      expect(loaded.coverCachePath, isNull);
      expect(loaded.duration, Duration.zero);
      expect(() => loaded.tags.add('changed'), throwsUnsupportedError);
      expect(() => loaded.remoteMetadata!['id'] = 99, throwsUnsupportedError);
    },
  );

  test('recommendation reads retain circle objects and strings', () async {
    await appDatabase.saveAllTracks([
      for (var index = 0; index < 2; index++)
        MusicTrack(
          path: '/local/circle$index/track.mp3',
          displayName: 'Track',
          groupKey: 'work$index',
          groupTitle: 'Unrelated work title',
          groupSubtitle: '',
          isSingle: true,
          remoteMetadata: {
            'circle': index == 0 ? {'name': ' Circle 0 '} : ' Circle 1 ',
          },
        ),
    ]);
    final tracks = await SqliteAsmrRepository(
      database: appDatabase,
    ).loadTracksForRecommendations();
    expect(
      tracks.map((track) => track.remoteCircleName),
      unorderedEquals(['Circle 0', 'Circle 1']),
    );
  });

  test(
    'slim recommendation reads preserve ranking and owned exclusions',
    () async {
      MusicTrack track(String path, {Map<String, Object?>? metadata}) =>
          MusicTrack(
            path: path,
            displayName: 'Track RJ000003',
            groupKey: 'work',
            groupTitle: 'Dream Circle RJ000004',
            groupSubtitle: 'RJ000005',
            isSingle: true,
            tags: const ['sleep', 'sleep', 'whisper'],
            remoteMetadata: metadata,
          );
      await appDatabase.saveAllTracks([
        track(
          '/local/RJ000002/track.mp3',
          metadata: {
            'id': 1,
            'sourceId': 'RJ000006',
            'circleName': 'Remote Circle',
            'tags': [
              'relax',
              {'name': 'rain'},
            ],
            'voiceActors': ['Mika'],
            'vas': [
              {'name': 'Yuki'},
            ],
            'unused': {
              'nested': ['payload'],
            },
          },
        ),
        track('content://audio/track2'),
        track('/local/invalid.mp3'),
        track('/local/non-map.mp3'),
      ]);
      await db.rawInsert(
        'INSERT OR REPLACE INTO track_remote_metadata (track_id, remote_metadata_json) '
        'VALUES ((SELECT id FROM tracks WHERE path = ?), ?)',
        ['/local/invalid.mp3', '{invalid'],
      );
      await db.rawInsert(
        'INSERT OR REPLACE INTO track_remote_metadata (track_id, remote_metadata_json) '
        'VALUES ((SELECT id FROM tracks WHERE path = ?), ?)',
        ['/local/non-map.mp3', '["non-map"]'],
      );
      final complete = await appDatabase.loadAllTracks();
      final slim = await SqliteAsmrRepository(
        database: appDatabase,
      ).loadTracksForRecommendations();
      expect(slim.where((track) => track.remoteMetadata == null), hasLength(3));
      final candidates = [
        for (var id = 1; id <= 100; id++)
          AsmrWork.fromJson({
            'id': id,
            'title': 'Candidate $id',
            'sourceId': 'RJ${id.toString().padLeft(6, '0')}',
            'circleName': id.isEven ? 'Remote Circle' : 'Dream Circle RJ000004',
            'tags': [if (id % 3 == 0) 'sleep', if (id % 4 == 0) 'rain'],
            'voiceActors': [if (id % 5 == 0) 'Mika', if (id % 7 == 0) 'Yuki'],
          }),
      ];
      const engine = AsmrRecommendationEngine();
      for (final seed in [0, 1, 2]) {
        List<int> rankedIds(List<MusicTrack> tracks) => engine
            .rank(
              candidates: candidates,
              localTracks: tracks,
              favoriteWorks: [candidates[6]],
              historyWorks: [candidates[7]],
              refreshSeed: seed,
            )
            .map((work) => work.id)
            .toList();
        final slimIds = rankedIds(slim);
        expect(slimIds, rankedIds(complete));
        expect(slimIds.toSet().intersection({1, 2, 3, 4, 5, 6, 7, 8}), isEmpty);
      }
    },
  );

  test(
    'insertTracks replaces existing rows and deleteTracks removes by path',
    () async {
      final original = MusicTrack(
        path: '/library/a.mp3',
        displayName: 'A',
        groupKey: '/library',
        groupTitle: 'Library',
        groupSubtitle: 'old',
        isSingle: false,
      );
      final replacement = MusicTrack(
        path: '/library/a.mp3',
        displayName: 'A renamed',
        groupKey: '/library',
        groupTitle: 'Library',
        groupSubtitle: 'new',
        isSingle: false,
      );

      await appDatabase.insertTracks([original]);
      await appDatabase.insertTracks([replacement]);

      var loaded = await appDatabase.loadAllTracks();
      expect(loaded, hasLength(1));
      expect(loaded.single.displayName, 'A renamed');
      expect(loaded.single.groupSubtitle, 'new');

      await appDatabase.deleteTracks(['/library/a.mp3']);

      loaded = await appDatabase.loadAllTracks();
      expect(loaded, isEmpty);
    },
  );

  test('replaceTrackPaths only rewrites affected track rows', () async {
    final original = MusicTrack(
      path: '/library/old/a.flac',
      displayName: 'A',
      groupKey: '/library/old',
      groupTitle: 'Old',
      groupSubtitle: 'Old',
      isSingle: false,
      tags: <String>['asmr'],
      coverCachePath: '/library/old/cover.jpg',
      remoteMetadataKind: 'asmr.one',
      remoteMetadata: <String, Object?>{'workId': 1},
    );
    final untouched = MusicTrack(
      path: '/library/other/b.flac',
      displayName: 'B',
      groupKey: '/library/other',
      groupTitle: 'Other',
      groupSubtitle: 'Other',
      isSingle: false,
      tags: <String>['sleep'],
    );
    final replacement = MusicTrack(
      path: '/library/new/a.flac',
      displayName: 'A',
      groupKey: '/library/new',
      groupTitle: 'New',
      groupSubtitle: 'New',
      isSingle: false,
      tags: <String>['asmr'],
      coverCachePath: '/library/new/cover.jpg',
      remoteMetadataKind: 'asmr.one',
      remoteMetadata: <String, Object?>{'workId': 1},
    );
    await appDatabase.saveAllTracks(<MusicTrack>[original, untouched]);

    await appDatabase.replaceTrackPaths(<String, MusicTrack>{
      original.path: replacement,
    });

    final loaded = await appDatabase.loadAllTracks();
    expect(
      loaded.map((track) => track.path),
      unorderedEquals(<String>[replacement.path, untouched.path]),
    );
    expect(
      (await appDatabase.loadTrackDetail(replacement.path))?.toJson(),
      replacement.toJson(),
    );
    expect(
      (await appDatabase.loadTrackDetail(untouched.path))?.toJson(),
      untouched.toJson(),
    );
    expect(await appDatabase.loadTrackDetail(original.path), isNull);
  });

  test(
    'replaceTrackPaths rejects duplicate destinations before writing',
    () async {
      final first = MusicTrack(
        path: '/library/a.flac',
        displayName: 'A',
        groupKey: '/library',
        groupTitle: 'Library',
        groupSubtitle: 'Library',
        isSingle: false,
      );
      final second = MusicTrack(
        path: '/library/b.flac',
        displayName: 'B',
        groupKey: '/library',
        groupTitle: 'Library',
        groupSubtitle: 'Library',
        isSingle: false,
      );
      await appDatabase.saveAllTracks(<MusicTrack>[first, second]);

      await expectLater(
        appDatabase.replaceTrackPaths(<String, MusicTrack>{
          first.path: MusicTrack(
            path: '/library/same.flac',
            displayName: 'A',
            groupKey: '/library',
            groupTitle: 'Library',
            groupSubtitle: 'Library',
            isSingle: false,
          ),
          second.path: MusicTrack(
            path: '/library/same.flac',
            displayName: 'B',
            groupKey: '/library',
            groupTitle: 'Library',
            groupSubtitle: 'Library',
            isSingle: false,
          ),
        }),
        throwsArgumentError,
      );

      expect(
        (await appDatabase.loadAllTracks()).map((track) => track.path),
        <String>[first.path, second.path],
      );
    },
  );

  test(
    'deleteTracks batches more than SQLite variable limit atomically',
    () async {
      final tracks = List<MusicTrack>.generate(
        1801,
        (index) => MusicTrack(
          path: '/library/$index.mp3',
          displayName: '$index',
          groupKey: '/library',
          groupTitle: 'Library',
          groupSubtitle: 'Library',
          isSingle: false,
          tags: const <String>['bulk'],
        ),
      );
      await appDatabase.insertTracks(tracks);

      await appDatabase.deleteTracks(
        tracks.map((track) => track.path).toList(growable: false),
      );

      expect(await appDatabase.loadAllTracks(), isEmpty);
      for (final table in <String>[
        'track_tags',
        'track_remote_metadata',
        'track_playback_state',
        'tracks',
      ]) {
        final rows = await db.rawQuery('SELECT COUNT(*) AS count FROM $table');
        final count = (rows.single['count'] as num).toInt();
        expect(count, 0, reason: table);
      }
    },
  );

  test('scan generation helpers keep only the current scan snapshot', () async {
    final first = MusicTrack(
      path: '/library/first.mp3',
      displayName: 'First',
      groupKey: '/library',
      groupTitle: 'Library',
      groupSubtitle: '1 track',
      isSingle: false,
    );
    final second = MusicTrack(
      path: '/library/second.mp3',
      displayName: 'Second',
      groupKey: '/library',
      groupTitle: 'Library',
      groupSubtitle: '1 track',
      isSingle: false,
    );

    final generationOne = await appDatabase.nextScanGeneration();
    await appDatabase.markTracksScanned([first], generation: generationOne);

    final generationTwo = await appDatabase.nextScanGeneration();
    await appDatabase.markTracksScanned([second], generation: generationTwo);
    await appDatabase.deleteTracksMissingFromGeneration(generationTwo);

    final loaded = await appDatabase.loadAllTracks();
    expect(loaded, hasLength(1));
    expect(loaded.single.path, second.path);
  });

  test('schema keeps the scan index and drops unused track indexes', () async {
    final indexes = await db.rawQuery('PRAGMA index_list(tracks)');
    final indexNames = indexes
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();

    expect(indexNames, contains('idx_tracks_scan_generation'));
    expect(indexNames, isNot(contains('idx_track_scan_generation')));
    expect(indexNames, isNot(contains('idx_tracks_group_key')));
    expect(indexNames, isNot(contains('idx_tracks_display_name')));

    final playbackIndexes = await db.rawQuery(
      'PRAGMA index_list(track_playback_state)',
    );
    final playbackIndexNames = playbackIndexes
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();
    expect(playbackIndexNames, isNot(contains('idx_tracks_last_played_at')));
    expect(playbackIndexNames, isNot(contains('idx_tracks_favorite')));
    expect(
      playbackIndexNames,
      isNot(contains('idx_track_playback_last_played')),
    );
    expect(playbackIndexNames, isNot(contains('idx_track_playback_favorite')));

    final columns = await db.rawQuery('PRAGMA table_info(tracks)');
    final columnNames = columns
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();

    expect(
      columnNames,
      containsAll([
        'id',
        'path',
        'scan_generation',
        'cover_cache_path',
        'manual_cover_path',
        'remote_cover_url',
      ]),
    );
    expect(columnNames, isNot(contains('remote_metadata_kind')));
    expect(columnNames, isNot(contains('remote_metadata_json')));

    final remoteColumns = await db.rawQuery(
      'PRAGMA table_info(track_remote_metadata)',
    );
    expect(
      remoteColumns.map((row) => row['name']),
      containsAll(['track_id', 'remote_metadata_kind', 'remote_metadata_json']),
    );
  });

  test('loadTrackSummaries reads only main track table fields', () async {
    final track = MusicTrack(
      path: '/library/meta.flac',
      displayName: 'Meta',
      groupKey: '/library',
      groupTitle: 'Library',
      groupSubtitle: '1 track',
      isSingle: false,
      lastPlayedPosition: const Duration(minutes: 5),
      isFavorite: true,
      tags: <String>['focus'],
      coverCachePath: '/cache/meta.png',
      remoteMetadataKind: 'asmr.one',
      remoteMetadata: <String, Object?>{'workId': 123},
    );
    await appDatabase.insertTracks([track]);

    final summary = (await appDatabase.loadTrackSummaries()).single;
    final detail = await appDatabase.loadTrackDetail(track.path);

    expect(summary.path, track.path);
    expect(summary.coverCachePath, isNull);
    expect(summary.remoteMetadataKind, isNull);
    expect(summary.tags, isEmpty);
    expect(summary.isFavorite, isFalse);
    expect(detail?.toJson(), track.toJson());
  });

  test(
    'loadStartupTracks keeps UI fields without eager metadata JSON',
    () async {
      final track = MusicTrack(
        path: '/library/startup.flac',
        displayName: 'Startup',
        groupKey: '/library',
        groupTitle: 'Library',
        groupSubtitle: '1 track',
        isSingle: false,
        lastPlayedPosition: const Duration(minutes: 3),
        isFavorite: true,
        tags: <String>['focus'],
        coverCachePath: '/cache/startup.png',
        manualCoverPath: '/manual/startup.png',
        remoteCoverUrl: 'https://example.com/startup.jpg',
        remoteMetadataKind: 'asmr.one',
        remoteMetadata: <String, Object?>{'workId': 456},
      );
      await appDatabase.insertTracks([track]);

      final startup = (await appDatabase.loadStartupTracks()).single;
      final detail = await appDatabase.loadTrackDetail(track.path);

      expect(startup.path, track.path);
      expect(startup.coverCachePath, track.coverCachePath);
      expect(startup.manualCoverPath, track.manualCoverPath);
      expect(startup.remoteCoverUrl, track.remoteCoverUrl);
      expect(startup.remoteMetadataKind, track.remoteMetadataKind);
      expect(startup.remoteMetadata, isNull);
      expect(startup.tags, isEmpty);
      expect(startup.isFavorite, isTrue);
      expect(startup.lastPlayedPosition, const Duration(minutes: 3));
      expect(detail?.toJson(), track.toJson());
    },
  );

  test('sessions preserve direct playback identity', () async {
    await repository.seedSessions(<PersistedPlaybackSession>[
      PersistedPlaybackSession(
        id: 'direct',
        trackPath: '/tracks/direct.mp3',
        isTemporary: true,
        loopModeIndex: 0,
        volume: 1,
        positionMs: 12000,
        durationMs: 30000,
        customQueueTracks: null,
        channelSwapEnabled: false,
        sortOrder: 0,
      ),
    ]);

    final restored = (await repository.loadAllSessions()).single;
    expect(restored.id, 'direct');
    expect(restored.isTemporary, isTrue);
    expect(restored.positionMs, 12000);
  });

  test('sessions persist custom queue tracks', () async {
    final queueTrack = MusicTrack(
      path: 'https://example.com/track.mp3',
      displayName: 'Track',
      groupKey: 'asmr-work-1',
      groupTitle: 'ASMR Work',
      groupSubtitle: 'RJ000001',
      isSingle: false,
      remoteCoverUrl: 'https://example.com/cover.jpg',
      remoteMetadataKind: 'asmr.one',
      remoteMetadata: <String, Object?>{
        'trackRelativePath': '01_mp3/track.mp3',
        'subtitleUrl': 'https://example.com/track.vtt',
      },
    );

    await repository.seedSessions(<PersistedPlaybackSession>[
      PersistedPlaybackSession(
        id: 'session_1',
        trackPath: 'https://example.com/track.mp3',
        loopModeIndex: 1,
        volume: 0.8,
        speed: 1.5,
        positionMs: 1200,
        durationMs: 3200,
        customQueueTracks: <MusicTrack>[queueTrack],
        channelSwapEnabled: false,
        audioEffects: AudioEffectsState(
          skipSilenceEnabled: true,
          noiseReductionEnabled: true,
          eqEnabled: true,
          eqPresetId: 'voice_clear',
          eqBandLevels: <int, double>{1000: 2.5},
        ),
        sortOrder: 0,
      ),
    ]);

    final loaded = await repository.loadAllSessions();
    expect(loaded, hasLength(1));
    expect(loaded.single.trackPath, 'https://example.com/track.mp3');
    expect(loaded.single.speed, closeTo(1.5, 0.001));
    expect(loaded.single.audioEffects.skipSilenceEnabled, isTrue);
    expect(loaded.single.audioEffects.noiseReductionEnabled, isTrue);
    expect(loaded.single.audioEffects.eqPresetId, 'voice_clear');
    expect(loaded.single.audioEffects.eqBandLevels[1000], 2.5);
    expect(loaded.single.customQueueTracks, hasLength(1));
    expect(
      loaded.single.customQueueTracks!.single.toJson(),
      queueTrack.toJson(),
    );
  });

  test(
    'sessions persist playback queue definition and duplicate index',
    () async {
      final track = MusicTrack(
        path: '/library/work/01.mp3',
        displayName: '01',
        groupKey: '/library/work',
        groupTitle: 'Work',
        groupSubtitle: 'Work',
        isSingle: false,
      );
      final queue = PlaybackQueueDefinition(
        name: 'Night queue',
        colorValue: 0xFF336699,
        entries: <PlaybackQueueEntry>[
          PlaybackQueueEntry(
            id: 'entry_1',
            kind: PlaybackQueueEntryKind.track,
            title: '01',
            tracks: <MusicTrack>[track],
          ),
          PlaybackQueueEntry(
            id: 'entry_2',
            kind: PlaybackQueueEntryKind.work,
            title: 'Work',
            workRootPath: '/library/work',
            tracks: <MusicTrack>[track],
          ),
        ],
      );

      await repository.seedSessions(<PersistedPlaybackSession>[
        PersistedPlaybackSession(
          id: 'queue_1',
          trackPath: track.path,
          loopModeIndex: 1,
          volume: 1,
          positionMs: 1500,
          durationMs: 3000,
          customQueueTracks: <MusicTrack>[track, track],
          playbackQueue: queue,
          currentQueueIndex: 1,
          channelSwapEnabled: false,
          sortOrder: 0,
        ),
      ]);

      final loaded = (await repository.loadAllSessions()).single;
      expect(loaded.playbackQueue?.name, 'Night queue');
      expect(loaded.playbackQueue?.colorValue, 0xFF336699);
      expect(loaded.playbackQueue?.entries, hasLength(2));
      expect(loaded.playbackQueue?.entries.last.workRootPath, '/library/work');
      expect(loaded.playbackQueue?.expandedTracks, hasLength(2));
      expect(loaded.currentQueueIndex, 1);
    },
  );

  test(
    'loadAllSessions restores multiple sessions with queues and effects',
    () async {
      final firstTrack = MusicTrack(
        path: '/library/work-a/01.mp3',
        displayName: 'A 01',
        groupKey: '/library/work-a',
        groupTitle: 'Work A',
        groupSubtitle: 'A',
        isSingle: false,
      );
      final secondTrack = MusicTrack(
        path: '/library/work-a/02.mp3',
        displayName: 'A 02',
        groupKey: '/library/work-a',
        groupTitle: 'Work A',
        groupSubtitle: 'A',
        isSingle: false,
      );
      final thirdTrack = MusicTrack(
        path: '/library/work-b/01.mp3',
        displayName: 'B 01',
        groupKey: '/library/work-b',
        groupTitle: 'Work B',
        groupSubtitle: 'B',
        isSingle: false,
      );
      final firstQueue = PlaybackQueueDefinition(
        name: 'Queue A',
        colorValue: 0xFFAA5500,
        entries: <PlaybackQueueEntry>[
          PlaybackQueueEntry(
            id: 'a_entry_1',
            kind: PlaybackQueueEntryKind.track,
            title: 'A 01',
            tracks: <MusicTrack>[firstTrack, firstTrack],
          ),
          PlaybackQueueEntry(
            id: 'a_entry_2',
            kind: PlaybackQueueEntryKind.track,
            title: 'A 02',
            tracks: <MusicTrack>[secondTrack],
          ),
        ],
      );
      final secondQueue = PlaybackQueueDefinition(
        name: 'Queue B',
        entries: <PlaybackQueueEntry>[
          PlaybackQueueEntry(
            id: 'b_entry_1',
            kind: PlaybackQueueEntryKind.work,
            title: 'Work B',
            workRootPath: '/library/work-b',
            tracks: <MusicTrack>[thirdTrack],
          ),
        ],
      );

      await repository.seedSessions(<PersistedPlaybackSession>[
        PersistedPlaybackSession(
          id: 'session_b',
          trackPath: '/library/work-b/01.mp3',
          loopModeIndex: 2,
          volume: 0.6,
          positionMs: 600,
          durationMs: 3000,
          customQueueTracks: <MusicTrack>[thirdTrack],
          playbackQueue: secondQueue,
          channelSwapEnabled: true,
          audioEffects: AudioEffectsState(
            volumeNormalizationEnabled: true,
            eqEnabled: true,
            eqBandLevels: <int, double>{400: -1.5, 1600: 2.0},
          ),
          sortOrder: 0,
        ),
        PersistedPlaybackSession(
          id: 'session_a',
          trackPath: '/library/work-a/01.mp3',
          loopModeIndex: 1,
          volume: 0.9,
          positionMs: 1200,
          durationMs: 5000,
          customQueueTracks: <MusicTrack>[firstTrack, secondTrack, firstTrack],
          playbackQueue: firstQueue,
          currentQueueIndex: 2,
          channelSwapEnabled: false,
          audioEffects: AudioEffectsState(
            skipSilenceEnabled: true,
            eqEnabled: true,
            eqPresetId: 'voice_clear',
            eqBandLevels: <int, double>{1000: 2.5},
          ),
          sortOrder: 1,
        ),
        PersistedPlaybackSession(
          id: 'session_c',
          trackPath: '/library/work-a/02.mp3',
          loopModeIndex: 1,
          volume: 1,
          positionMs: 0,
          durationMs: 1000,
          customQueueTracks: <MusicTrack>[firstTrack, secondTrack, firstTrack],
          channelSwapEnabled: false,
          sortOrder: 2,
        ),
      ]);

      final loaded = await repository.loadAllSessions();

      expect(loaded.map((session) => session.id), <String>[
        'session_b',
        'session_a',
        'session_c',
      ]);
      expect(loaded.first.channelSwapEnabled, isTrue);
      expect(loaded.first.audioEffects.volumeNormalizationEnabled, isTrue);
      expect(loaded.first.audioEffects.eqBandLevels, <int, double>{
        400: -1.5,
        1600: 2.0,
      });
      expect(
        loaded.first.playbackQueue?.entries.single.workRootPath,
        '/library/work-b',
      );
      expect(loaded.first.customQueueTracks, isNull);

      final restoredQueue = loaded[1].playbackQueue!;
      expect(restoredQueue.name, 'Queue A');
      expect(restoredQueue.colorValue, 0xFFAA5500);
      expect(restoredQueue.entries.map((entry) => entry.id), <String>[
        'a_entry_1',
        'a_entry_2',
      ]);
      expect(
        restoredQueue.entries.first.tracks.map((track) => track.path),
        <String>[firstTrack.path, firstTrack.path],
      );
      expect(
        loaded.last.customQueueTracks?.map((track) => track.path),
        <String>[firstTrack.path, secondTrack.path, firstTrack.path],
      );
      expect(loaded[1].currentQueueIndex, 2);
      expect(loaded[1].audioEffects.eqPresetId, 'voice_clear');
      expect(loaded[1].audioEffects.eqBandLevels[1000], 2.5);
    },
  );

  test(
    'session restoration keeps large nested remote queues ordered and immutable',
    () async {
      final tracks = List.generate(
        1001,
        (index) => MusicTrack(
          path: 'https://example.com/$index.mp3',
          displayName: 'Track $index',
          groupKey: 'asmr-work-1',
          groupTitle: 'Remote work',
          groupSubtitle: 'RJ000001',
          isSingle: false,
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: {
            'trackDirectoryPath': '01_mp3',
            'trackRelativePath': '01_mp3/$index.mp3',
            'subtitles': [
              {
                'url': 'https://example.com/$index.vtt',
                'languages': ['zh', 'ja'],
              },
            ],
          },
        ),
      );
      await repository.seedSessions([
        PersistedPlaybackSession(
          id: 'large_remote',
          trackPath: tracks[500].path,
          loopModeIndex: 1,
          volume: 0.75,
          positionMs: 1234,
          durationMs: 5678,
          customQueueTracks: [...tracks, tracks.first],
          currentQueueIndex: 500,
          channelSwapEnabled: true,
          audioEffects: AudioEffectsState(eqBandLevels: {1000: 2.5}),
          sortOrder: 0,
        ),
      ]);

      final loaded = (await repository.loadAllSessions()).single;
      final restored = loaded.customQueueTracks!;
      expect(restored.map((track) => track.path), [
        ...tracks.map((track) => track.path),
        tracks.first.path,
      ]);
      expect(restored[500].toJson(), tracks[500].toJson());
      expect(restored.last.toJson(), tracks.first.toJson());
      expect(loaded.currentQueueIndex, 500);
      expect(loaded.positionMs, 1234);
      expect(loaded.channelSwapEnabled, isTrue);
      expect(loaded.audioEffects.eqBandLevels, {1000: 2.5});
      final metadata = restored[500].remoteMetadata!;
      final subtitles = metadata['subtitles'] as List;
      final subtitle = subtitles.single as Map;
      expect(
        () => metadata['trackDirectoryPath'] = 'changed',
        throwsUnsupportedError,
      );
      expect(() => subtitles.clear(), throwsUnsupportedError);
      expect(
        () => (subtitle['languages'] as List).clear(),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'upsertSession preserves unrelated sessions and skipped queue and effects',
    () async {
      final first = _playbackSession('a');
      final second = _playbackSession('b');
      await repository.seedSessions([first, second]);
      final beforeA = await _sessionTableRows(db, 'a');
      final beforeB = await _sessionTableRows(db, 'b');
      await _forbidSessionWrites(db, 'b', _sessionTables);
      await _forbidSessionWrites(db, 'a', _sessionTables.skip(2));

      final update = _playbackSession(
        'a',
        positionMs: 6400,
        volume: 0.4,
        queue: _UnreadQueue(),
        customTracks: _UnreadTracks(),
      );
      await repository.upsertSession(
        update,
        includeQueue: false,
        includeEffects: false,
      );
      await repository.upsertSessionPlaybackStates([update]);

      final afterA = await _sessionTableRows(db, 'a');
      expect(await _sessionTableRows(db, 'b'), beforeB);
      for (final table in _sessionTables.skip(2)) {
        expect(afterA[table], beforeA[table], reason: table);
      }
      final restored = (await repository.loadAllSessions()).singleWhere(
        (session) => session.id == 'a',
      );
      expect(restored.positionMs, 6400);
      expect(restored.volume, 0.4);
      expect(restored.playbackQueue?.entries.single.tracks, hasLength(2));
      expect(restored.audioEffects.eqBandLevels, {1000: 2.5});
    },
  );

  test(
    'single session upsert replaces its queue and effects with duplicate positions intact',
    () async {
      await repository.upsertSession(_playbackSession('a'));
      await repository.upsertSession(_playbackSession('b'));
      final beforeB = await _sessionTableRows(db, 'b');
      await _forbidSessionWrites(db, 'b', _sessionTables);
      final replacement = _playbackSession(
        'a',
        queue: PlaybackQueueDefinition(
          name: 'Updated queue',
          entries: [
            PlaybackQueueEntry(
              id: 'replacement',
              kind: PlaybackQueueEntryKind.track,
              title: 'Repeated track',
              tracks: [_playbackTrack('new'), _playbackTrack('new')],
            ),
          ],
        ),
        effects: AudioEffectsState(
          eqEnabled: true,
          eqBandLevels: const {400: -2},
          noiseReductionEnabled: true,
        ),
      );
      await repository.upsertSession(replacement);

      final restored = (await repository.loadAllSessions()).singleWhere(
        (session) => session.id == 'a',
      );
      expect(restored.playbackQueue?.name, 'Updated queue');
      expect(restored.playbackQueue?.entries.single.id, 'replacement');
      expect(
        restored.playbackQueue?.entries.single.tracks.map(
          (track) => track.path,
        ),
        ['/playback/new.mp3', '/playback/new.mp3'],
      );
      expect(restored.currentQueueIndex, 1);
      expect(restored.audioEffects.eqBandLevels, {400: -2});
      expect(restored.audioEffects.noiseReductionEnabled, true);
      expect(await _sessionTableRows(db, 'b'), beforeB);
    },
  );

  test(
    'removed current occurrence survives queue persistence and clears after advance',
    () async {
      final repeated = _playbackTrack('repeated');
      final removed = repeated.copyWith(
        remoteCoverUrl: 'https://example.com/removed.jpg',
      );
      final queue = PlaybackQueueDefinition(
        name: 'Retained playback',
        entries: [
          PlaybackQueueEntry(
            id: 'remaining',
            kind: PlaybackQueueEntryKind.track,
            title: 'Remaining occurrence',
            tracks: [repeated],
          ),
        ],
      );
      PersistedPlaybackSession record({required bool detached}) =>
          PersistedPlaybackSession(
            id: 'detached',
            trackPath: repeated.path,
            loopModeIndex: 1,
            volume: 1,
            positionMs: 4200,
            durationMs: 9000,
            customQueueTracks: detached ? [removed, repeated] : [repeated],
            playbackQueue: queue,
            channelSwapEnabled: false,
            sortOrder: 0,
          );

      await repository.upsertSession(record(detached: true));
      final restored = (await repository.loadAllSessions()).single;
      expect(restored.customQueueTracks?.map((track) => track.remoteCoverUrl), [
        'https://example.com/removed.jpg',
        repeated.remoteCoverUrl,
      ]);
      expect(restored.playbackQueue?.entries.single.tracks.length, 1);
      expect(restored.positionMs, 4200);

      await repository.upsertSession(record(detached: false));
      final advanced = (await repository.loadAllSessions()).single;
      expect(advanced.customQueueTracks, isNull);
      expect(advanced.playbackQueue?.expandedTracks.single.path, repeated.path);
      expect(
        await db.query(
          'playback_queue_entry_tracks',
          where: 'entry_id = ?',
          whereArgs: ['__custom_queue__'],
        ),
        isEmpty,
      );
    },
  );

  test(
    'single session upsert rolls back all tables when queue persistence fails',
    () async {
      await repository.seedSessions([
        _playbackSession('a'),
        _playbackSession('b'),
      ]);
      final beforeA = await _sessionTableRows(db, 'a');
      final beforeB = await _sessionTableRows(db, 'b');
      await db.execute('''
      CREATE TEMP TRIGGER reject_queue_write BEFORE INSERT ON playback_queue_entry_tracks
      WHEN NEW.session_id = 'a'
      BEGIN SELECT RAISE(ABORT, 'queue persistence failed'); END
    ''');

      await expectLater(
        repository.upsertSession(
          _playbackSession('a', positionMs: 9500, volume: 0.2),
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(await _sessionTableRows(db, 'a'), beforeA);
      expect(await _sessionTableRows(db, 'b'), beforeB);
    },
  );

  test(
    'deleteSessions removes only target session rows and safely ignores unknown ids',
    () async {
      await repository.seedSessions([
        _playbackSession('a'),
        _playbackSession('b'),
      ]);
      final beforeB = await _sessionTableRows(db, 'b');
      await _forbidSessionWrites(db, 'b', _sessionTables);

      await repository.deleteSessions(['a', 'missing']);
      await repository.deleteSessions(const []);
      final deleted = await _sessionTableRows(db, 'a');
      expect(deleted.values, everyElement(isEmpty));
      expect(await _sessionTableRows(db, 'b'), beforeB);
      expect((await repository.loadAllSessions()).single.id, 'b');
    },
  );

  test('updateSessionOrder only changes session sort order', () async {
    await repository.seedSessions(<PersistedPlaybackSession>[
      PersistedPlaybackSession(
        id: 'session_1',
        trackPath: '/library/a.mp3',
        loopModeIndex: 1,
        volume: 0.8,
        positionMs: 1200,
        durationMs: 3200,
        customQueueTracks: null,
        channelSwapEnabled: false,
        sortOrder: 0,
      ),
      PersistedPlaybackSession(
        id: 'session_2',
        trackPath: '/library/b.mp3',
        loopModeIndex: 1,
        volume: 0.4,
        positionMs: 2200,
        durationMs: 4200,
        customQueueTracks: null,
        channelSwapEnabled: true,
        sortOrder: 1,
      ),
    ]);

    await repository.updateSessionOrder(['session_2', 'session_1']);

    final loaded = await repository.loadAllSessions();
    expect(loaded.map((session) => session.id), ['session_2', 'session_1']);
    expect(loaded.first.volume, closeTo(0.4, 0.001));
    expect(loaded.first.channelSwapEnabled, isTrue);
    expect(loaded.last.positionMs, 1200);
  });

  test(
    'queue reorder stores entry order and playback index together',
    () async {
      final firstTrack = MusicTrack(
        path: '/library/work/01.mp3',
        displayName: '01',
        groupKey: '/library/work',
        groupTitle: 'Work',
        groupSubtitle: 'Work',
        isSingle: false,
      );
      final secondTrack = MusicTrack(
        path: '/library/work/02.mp3',
        displayName: '02',
        groupKey: '/library/work',
        groupTitle: 'Work',
        groupSubtitle: 'Work',
        isSingle: false,
      );
      final queue = PlaybackQueueDefinition(
        name: 'Night queue',
        entries: <PlaybackQueueEntry>[
          PlaybackQueueEntry(
            id: 'entry_1',
            kind: PlaybackQueueEntryKind.track,
            title: '01',
            tracks: <MusicTrack>[firstTrack],
          ),
          PlaybackQueueEntry(
            id: 'entry_2',
            kind: PlaybackQueueEntryKind.track,
            title: '02',
            tracks: <MusicTrack>[secondTrack],
          ),
        ],
      );

      await repository.seedSessions(<PersistedPlaybackSession>[
        PersistedPlaybackSession(
          id: 'queue_1',
          trackPath: firstTrack.path,
          loopModeIndex: 1,
          volume: 1,
          positionMs: 0,
          durationMs: 0,
          customQueueTracks: queue.expandedTracks,
          playbackQueue: queue,
          channelSwapEnabled: false,
          sortOrder: 0,
        ),
      ]);

      await repository.upsertSession(
        PersistedPlaybackSession(
          id: 'queue_1',
          trackPath: firstTrack.path,
          loopModeIndex: 1,
          volume: 1,
          positionMs: 1200,
          durationMs: 0,
          customQueueTracks: null,
          currentQueueIndex: 1,
          channelSwapEnabled: false,
          sortOrder: 0,
        ),
        includeQueue: false,
        includeEffects: false,
        queueEntryPositions: {'entry_2': 0, 'entry_1': 1},
      );
      final reordered = (await repository.loadAllSessions()).single;
      expect(
        reordered.playbackQueue,
        queue.copyWith(entries: queue.entries.reversed.toList()),
      );
      expect(reordered.trackPath, firstTrack.path);
      expect(reordered.currentQueueIndex, 1);
      expect(reordered.positionMs, 1200);
    },
  );

  test('audio details round-trip and delete targets in one batch', () async {
    final target = AudioDetailTarget.libraryRootFolder('/library/root');
    final secondTarget = AudioDetailTarget.libraryRootFolder(
      '/library/root/work',
    );
    final detail = AudioDetail(
      target: target,
      rjCode: 'RJ123456',
      workTitle: 'Work',
      circleName: 'Circle',
      voiceActors: const <String>['A', 'B'],
      tags: const <String>['tag'],
      cardCoverPath: '/library/root/cover.jpg',
      cardCoverSelected: true,
      releaseDate: DateTime(2024, 5, 6),
      duration: const Duration(hours: 1, minutes: 2, seconds: 3),
      salesCount: 1234,
      rating: 4.5,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );

    await repository.upsertMany(<AudioDetail>[
      detail,
      AudioDetail.empty(secondTarget),
    ]);

    final loaded = await repository.load(target);
    expect(loaded?.rjCode, 'RJ123456');
    expect(loaded?.voiceActors, const <String>['A', 'B']);
    expect(loaded?.tags, const <String>['tag']);
    expect(loaded?.cardCoverPath, '/library/root/cover.jpg');
    expect(loaded?.cardCoverSelected, isTrue);
    expect(loaded?.releaseDate, DateTime(2024, 5, 6));
    expect(loaded?.duration, const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(loaded?.salesCount, 1234);
    expect(loaded?.rating, 4.5);

    await repository.deleteMany(<AudioDetailTarget>[
      target,
      secondTarget,
      target,
    ]);

    expect(await repository.load(target), isNull);
    expect(await repository.load(secondTarget), isNull);
  });

  test(
    'bulk audio details keep ordered values within each target type',
    () async {
      final folders = List.generate(
        903,
        (index) => AudioDetailTarget.libraryRootFolder('/library/work $index'),
      );
      final file = AudioDetailTarget.singleAudioFile(folders.last.targetPath);
      await repository.upsertMany([
        for (final folder in folders)
          AudioDetail.empty(folder).copyWith(
            voiceActors: ['Second actor', 'First actor'],
            tags: ['Z', 'A'],
          ),
        AudioDetail.empty(
          file,
        ).copyWith(voiceActors: ['File actor'], tags: ['File tag']),
      ]);

      final loaded = await repository.loadMany([
        ...folders,
        file,
        folders.first,
        AudioDetailTarget.libraryRootFolder('/library/missing'),
      ]);

      expect(loaded, hasLength(folders.length + 1));
      for (final detail in loaded) {
        final isFile = detail.target.targetType == file.targetType;
        expect(
          detail.voiceActors,
          isFile ? ['File actor'] : ['Second actor', 'First actor'],
        );
        expect(detail.tags, isFile ? ['File tag'] : ['Z', 'A']);
      }
    },
  );

  test('audio detail target uniqueness supplies its lookup index', () async {
    final indexes = await db.rawQuery('PRAGMA index_list(audio_details)');
    final indexNames = indexes
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();

    expect(indexNames, isNot(contains('idx_audio_details_target')));
    expect(indexes.where((row) => row['unique'] == 1), hasLength(1));
    final name = indexes.singleWhere((row) => row['unique'] == 1)['name'];
    expect(
      (await db.rawQuery(
        'PRAGMA index_info("$name")',
      )).map((row) => row['name']),
      ['target_type', 'target_path'],
    );
  });

  test('time segment labels round-trip sort and delete by id', () async {
    final first = TimeSegmentLabel(
      id: 'segment_1',
      trackKey: '/library/a.mp3',
      name: 'Opening',
      start: const Duration(seconds: 5),
      end: const Duration(seconds: 12),
      colorValue: 0xFFE57373,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final second = TimeSegmentLabel(
      id: 'segment_2',
      trackKey: '/library/a.mp3',
      name: 'Earlier',
      start: const Duration(seconds: 1),
      end: const Duration(seconds: 3),
      colorValue: 0xFF64B5F6,
      createdAt: DateTime.fromMillisecondsSinceEpoch(2000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );

    await repository.upsertTimeSegmentLabel(first);
    await repository.upsertTimeSegmentLabel(second);

    var labels = await repository.loadTimeSegmentLabels('/library/a.mp3');
    expect(labels.map((label) => label.id), ['segment_2', 'segment_1']);
    expect(labels.last.name, 'Opening');
    expect(labels.last.start, const Duration(seconds: 5));

    await repository.deleteTimeSegmentLabel('segment_2');

    labels = await repository.loadTimeSegmentLabels('/library/a.mp3');
    expect(labels.map((label) => label.id), ['segment_1']);
  });

  test('time segment labels retarget track keys after rename', () async {
    final label = TimeSegmentLabel(
      id: 'segment_1',
      trackKey: PathMatcher.normalize('/library/old/01.mp3'),
      name: 'Part',
      start: const Duration(seconds: 2),
      end: const Duration(seconds: 8),
      colorValue: 0xFFE57373,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
    );
    await repository.upsertTimeSegmentLabel(label);

    await appDatabase.retargetTimeSegmentLabelsWithinPath(
      oldRoot: '/library/old',
      newRoot: '/library/new',
    );

    expect(
      await repository.loadTimeSegmentLabels(
        PathMatcher.normalize('/library/old/01.mp3'),
      ),
      isEmpty,
    );
    final moved = await repository.loadTimeSegmentLabels(
      PathMatcher.normalize('/library/new/01.mp3'),
    );
    expect(moved.single.id, 'segment_1');

    await appDatabase.retargetTimeSegmentLabels(
      oldTrackKey: PathMatcher.normalize('/library/new/01.mp3'),
      newTrackKey: PathMatcher.normalize('/library/new/renamed.mp3'),
    );

    expect(
      await repository.loadTimeSegmentLabels(
        PathMatcher.normalize('/library/new/01.mp3'),
      ),
      isEmpty,
    );
    final renamed = await repository.loadTimeSegmentLabels(
      PathMatcher.normalize('/library/new/renamed.mp3'),
    );
    expect(renamed.single.name, 'Part');
  });

  test(
    'retargetTimeSegmentLabels matches Windows case variants and SAF URI aliases',
    () async {
      await repository.upsertTimeSegmentLabel(
        TimeSegmentLabel(
          id: 'segment_win',
          trackKey: r'C:\Library\Work\01.mp3',
          name: 'WinPart',
          start: const Duration(seconds: 1),
          end: const Duration(seconds: 5),
          colorValue: 0xFFE57373,
          createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
      );
      await appDatabase.retargetTimeSegmentLabels(
        oldTrackKey: 'c:/library/work/01.mp3',
        newTrackKey: r'C:\Library\Work\01-renamed.mp3',
      );
      expect(
        await repository.loadTimeSegmentLabels(r'C:\Library\Work\01.mp3'),
        isEmpty,
      );
      final renamedWin = await repository.loadTimeSegmentLabels(
        r'C:\Library\Work\01-renamed.mp3',
      );
      expect(renamedWin.single.id, 'segment_win');

      const safTree =
          'content://com.android.externalstorage.documents/tree/primary%3ALibrary';
      const safDocOld = '$safTree/document/primary%3ALibrary%2F01.mp3';
      const safSyntheticOld = '$safTree::01.mp3';
      const safDocNew = '$safTree/document/primary%3ALibrary%2F02.mp3';
      await repository.upsertTimeSegmentLabel(
        TimeSegmentLabel(
          id: 'segment_saf',
          trackKey: safDocOld,
          name: 'SafPart',
          start: const Duration(seconds: 2),
          end: const Duration(seconds: 9),
          colorValue: 0xFF64B5F6,
          createdAt: DateTime.fromMillisecondsSinceEpoch(2000),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
        ),
      );
      await appDatabase.retargetTimeSegmentLabels(
        oldTrackKey: safSyntheticOld,
        newTrackKey: safDocNew,
      );
      expect(await repository.loadTimeSegmentLabels(safDocOld), isEmpty);
      final renamedSaf = await repository.loadTimeSegmentLabels(safDocNew);
      expect(renamedSaf.single.id, 'segment_saf');
    },
  );

  test('schema creates time segment label track index', () async {
    final indexes = await db.rawQuery('PRAGMA index_list(time_segment_labels)');
    final indexNames = indexes
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();

    expect(indexNames, contains('idx_time_segment_labels_track'));
  });

  test('library entries persist full tree rows and state updates', () async {
    final folder = LibraryEntry.folder(
      libraryPath: '/library',
      path: '/library/work',
      parentPath: '/library',
      state: LibraryEntryState.active,
      displayName: 'work',
    );
    final track = LibraryEntry.track(
      libraryPath: '/library',
      track: MusicTrack(
        path: '/library/work/01.mp3',
        displayName: '01',
        groupKey: '/library/work',
        groupTitle: 'work',
        groupSubtitle: '/library/work',
        isSingle: false,
        isVideo: true,
        scannedAt: DateTime.fromMillisecondsSinceEpoch(7000),
        fileSizeBytes: 128,
        modifiedAt: DateTime.fromMillisecondsSinceEpoch(8000),
      ),
      parentPath: '/library/work',
      state: LibraryEntryState.active,
    );

    await repository.upsertLibraryEntries([folder, track]);
    await repository.setLibraryEntriesState('/library', [
      '/library/work',
      '/library/work/01.mp3',
    ], LibraryEntryState.excluded);

    final loaded = await repository.loadLibraryEntries('/library');
    expect(loaded, hasLength(2));
    expect(
      loaded.where((entry) => entry.isExcluded).map((entry) => entry.path),
      containsAll([
        PathMatcher.normalize('/library/work'),
        PathMatcher.normalize('/library/work/01.mp3'),
      ]),
    );
    expect(
      loaded.singleWhere((entry) => entry.isTrack).toTrack().isVideo,
      true,
    );

    final indexes = await db.rawQuery('PRAGMA index_list(library_entries)');
    final indexNames = indexes
        .map((row) => row['name'] as String?)
        .whereType<String>()
        .toSet();
    expect(indexNames, contains('idx_library_entries_path'));
    expect(indexNames, isNot(contains('idx_library_entries_library')));
    expect(indexNames, isNot(contains('idx_library_entries_state')));
  });

  test('library path changes are scoped to their root across chunks', () async {
    const root = '/library';
    const otherRoot = '/other';
    final paths = List.generate(905, (index) => '$root/work $index');
    await repository.upsertLibraryEntries([
      for (final path in paths)
        LibraryEntry.folder(
          libraryPath: root,
          path: path,
          parentPath: root,
          displayName: path,
          state: LibraryEntryState.active,
        ),
      LibraryEntry.folder(
        libraryPath: otherRoot,
        path: paths.last,
        parentPath: otherRoot,
        displayName: 'Other root',
        state: LibraryEntryState.active,
      ),
    ]);

    await repository.setLibraryEntriesState(root, [
      ...paths,
      paths.first,
    ], LibraryEntryState.excluded);

    final updated = await repository.loadLibraryEntries(root);
    expect(updated, hasLength(paths.length));
    expect(updated.every((entry) => entry.isExcluded), isTrue);
    expect(
      (await repository.loadLibraryEntries(otherRoot)).single.isExcluded,
      isFalse,
    );

    await repository.deleteLibraryEntries(root, paths.take(904));
    expect(
      (await repository.loadLibraryEntries(root)).single.path,
      PathMatcher.normalize(paths.last),
    );
    expect(await repository.loadLibraryEntries(otherRoot), hasLength(1));
  });

  test(
    'ASMR work loading and unreferenced cleanup handle >= 1000 works across chunks',
    () async {
      final works = List<AsmrWorkRecord>.generate(
        1050,
        (index) => AsmrWorkRecord(
          id: index + 1,
          workKey: 'asmr:${index + 1}',
          title: 'Work $index',
          circleName: 'Circle',
          sourceId: 'RJ${(index + 1).toString().padLeft(6, '0')}',
          sourceType: 'asmr',
          sourceUrl: '',
          coverUrl: '',
          thumbnailUrl: '',
          mainCoverUrl: '',
          releaseDate: null,
          createDate: null,
          duration: Duration.zero,
          dlCount: 0,
          reviewCount: 0,
          rating: 0,
          voiceActors: ['VA $index'],
          tags: ['Tag $index'],
          hasSubtitle: false,
          isFavorite: false,
        ),
      );
      await appDatabase.saveAsmrWorkList('history', works);

      final loaded = await appDatabase.loadAsmrWorkList('history');
      expect(loaded, hasLength(1050));
      expect(loaded.first.voiceActors, ['VA 0']);
      expect(loaded.last.tags, ['Tag 1049']);

      Future<int> writeCount() async =>
          (await db.rawQuery('SELECT total_changes() AS count')).single['count']
              as int;
      final before = await writeCount();
      await appDatabase.saveAsmrAccountSyncState(const [], works, const []);
      expect(await writeCount(), before);

      await appDatabase.saveAsmrHistoryState(works.first, [
        works.first.workKey,
      ], null);

      expect(await db.query('asmr_works'), hasLength(1));
      expect(await db.query('asmr_work_voice_actors'), hasLength(1));
      expect(await db.query('asmr_work_tags'), hasLength(1));
    },
  );

  test(
    'paged playback queue entries and tracks load across > 512 rows',
    () async {
      final entries = <PlaybackQueueEntry>[
        PlaybackQueueEntry(
          id: 'entry_000',
          kind: PlaybackQueueEntryKind.work,
          title: 'Many tracks',
          tracks: List<MusicTrack>.generate(
            520,
            (index) =>
                _playbackTrack('track_${index.toString().padLeft(3, '0')}'),
          ),
        ),
        for (var i = 1; i < 520; i++)
          PlaybackQueueEntry(
            id: 'entry_${i.toString().padLeft(3, '0')}',
            kind: PlaybackQueueEntryKind.track,
            title: 'Entry $i',
            tracks: [_playbackTrack('single_$i')],
          ),
      ];
      final sqlite = SqlitePlaybackRepository(database: appDatabase);
      await sqlite.upsertSession(
        _playbackSession(
          'paged',
          queue: PlaybackQueueDefinition(name: 'Paged', entries: entries),
        ),
      );

      final loaded = (await sqlite.loadSessionQueue('paged'))!;
      expect(loaded.playbackQueue!.entries, hasLength(520));
      expect(loaded.playbackQueue!.entries.first.tracks, hasLength(520));
      expect(
        loaded.playbackQueue!.entries.first.tracks.last.displayName,
        'track_519',
      );
      expect(loaded.playbackQueue!.entries.last.id, 'entry_519');
    },
  );

  test(
    'listening batch import accumulates days and keeps newest track metadata',
    () async {
      ListeningWorkRecord work(String title, int ms, int playedAt) =>
          ListeningWorkRecord(
            workKey: 'work-1',
            track: MusicTrack(
              path: '/listening/work-1.mp3',
              displayName: title,
              groupKey: 'work-1',
              groupTitle: title,
              groupSubtitle: '',
              isSingle: true,
            ),
            milliseconds: ms,
            lastPlayedAtMs: playedAt,
          );

      await appDatabase.seedListeningHistory([work('Legacy', 0, 100)]);
      expect(
        await appDatabase.importListeningBatch('b1', [
          ListeningDayRecord(
            date: '2026-11-17',
            totalMs: 1000,
            works: [work('Newer', 1000, 300)],
          ),
        ]),
        isTrue,
      );
      expect(
        await appDatabase.importListeningBatch('b1', [
          ListeningDayRecord(
            date: '2026-11-17',
            totalMs: 1000,
            works: [work('Duplicate', 1000, 999)],
          ),
        ]),
        isFalse,
      );
      expect(
        await appDatabase.importListeningBatch('b2', [
          ListeningDayRecord(
            date: '2026-11-17',
            totalMs: 500,
            works: [work('Stale', 500, 200)],
          ),
        ]),
        isTrue,
      );

      expect(await appDatabase.loadListeningDays(), [
        {'date': '2026-11-17', 'milliseconds': 1500},
      ]);
      expect(await db.query('listening_work_days'), [
        {'date': '2026-11-17', 'work_key': 'work-1', 'milliseconds': 1500},
      ]);
      final history = (await appDatabase.loadListeningHistory()).single;
      expect(history['last_played_at_ms'], 300);
      expect(history['legacy_order'], 0);
      expect(history['display_name'], 'Newer');
    },
  );

  test(
    'close while open is pending closes aborted handle and never hands closed db',
    () async {
      final firstOpenStarted = Completer<void>();
      final firstOpenGate = Completer<Database>();
      late final Database secondDb;
      var opens = 0;
      final racingDb = AppDatabase.forTest(
        opener: () async {
          opens++;
          if (opens == 1) {
            firstOpenStarted.complete();
            return firstOpenGate.future;
          }
          secondDb = await SqliteDatabase.open(
            inMemoryDatabasePath
          );
          await AppDatabase.createSchemaForTest(secondDb);
          return secondDb;
        },
      );
      addTearDown(racingDb.close);

      final firstCaller = racingDb.databaseForTest;
      final secondCaller = racingDb.databaseForTest;
      await firstOpenStarted.future;
      final closing = racingDb.close();

      final abortedDb = await SqliteDatabase.open(
        inMemoryDatabasePath
      );
      await AppDatabase.createSchemaForTest(abortedDb);
      firstOpenGate.complete(abortedDb);

      await closing;
      final results = await Future.wait([firstCaller, secondCaller]);
      expect(abortedDb.isOpen, isFalse);
      expect(results[0], same(secondDb));
      expect(results[1], same(secondDb));
      expect(results[0].isOpen, isTrue);
    },
  );

  test(
    'schema upgrade from v23 to v29 succeeds when favorite_updated_at_ms is absent',
    () async {
      final legacy = await SqliteDatabase.open(
        inMemoryDatabasePath
      );
      addTearDown(legacy.close);
      await AppDatabase.createSchemaForTest(legacy);
      await legacy.execute('DROP INDEX IF EXISTS idx_track_playback_sync_active');
      await legacy.execute(
        'ALTER TABLE track_playback_state DROP COLUMN favorite_updated_at_ms',
      );
      await legacy.execute(
        'ALTER TABLE track_playback_state DROP COLUMN progress_updated_at_ms',
      );
      await legacy.execute(
        'ALTER TABLE sync_track_states DROP COLUMN progress_updated_at_ms',
      );
      final trackId = await legacy.insert('tracks', {
        'path': '/legacy/fav.mp3',
        'display_name': 'Fav',
        'group_key': '/legacy',
        'group_title': 'Legacy',
        'group_subtitle': '',
      });
      await legacy.insert('track_playback_state', {
        'track_id': trackId,
        'last_played_position_ms': 5000,
        'last_played_at_ms': 1700000000000,
        'is_favorite': 1,
      });

      await AppDatabase.upgradeSchemaForTest(legacy, 23, 29);

      final rows = await legacy.query(
        'track_playback_state',
        where: 'track_id = ?',
        whereArgs: [trackId],
      );
      expect(rows.single['favorite_updated_at_ms'], 1700000000000);
      final indexes = await legacy.rawQuery(
        'PRAGMA index_list(track_playback_state)',
      );
      expect(
        indexes.map((row) => row['name']),
        contains('idx_track_playback_sync_active'),
      );
    },
  );

  test(
    'EXPLAIN QUERY PLAN uses partial indexes and avoids temp B-tree on tags and sync queries',
    () async {
      Future<String> plan(String sql, [List<Object?>? args]) async {
        final rows = await db.rawQuery('EXPLAIN QUERY PLAN $sql', args);
        return rows.map((row) => row['detail']).join(' | ');
      }

      final syncPlan = await plan('''
        SELECT t.path FROM track_playback_state p
        JOIN tracks t ON p.track_id = t.id
        WHERE p.last_played_position_ms > 0 OR p.last_played_at_ms > 0
          OR p.favorite_updated_at_ms > 0 OR p.progress_updated_at_ms > 0
          OR p.is_favorite != 0
      ''');
      expect(syncPlan, contains('idx_track_playback_sync_active'));
      expect(syncPlan, isNot(contains('TEMP B-TREE')));

      final rjPlan = await plan(
        "SELECT target_type, target_path, rj_code FROM audio_details "
        "WHERE rj_code != '' AND rj_code COLLATE NOCASE IN (?, ?)",
        ['RJ123456', 'RJ654321'],
      );
      expect(rjPlan, contains('idx_audio_details_rj_code'));

      final excludedPlan = await plan(
        "SELECT path FROM library_entries WHERE state = 'excluded' LIMIT 1",
      );
      expect(excludedPlan, contains('idx_library_entries_excluded'));

      final tagsPlan = await plan(
        'SELECT t.path, g.tag FROM track_tags g '
        'JOIN tracks t ON t.id = g.track_id '
        'ORDER BY g.track_id ASC, g.sort_order ASC',
      );
      expect(tagsPlan, contains('idx_track_tags_track_order'));
      expect(tagsPlan, isNot(contains('TEMP B-TREE')));

      final queueSeekPlan = await plan(
        'SELECT session_id, entry_id, sort_order FROM playback_queue_entry_tracks '
        'WHERE session_id IN (?) AND entry_id >= ? AND (entry_id > ? OR sort_order > ?) '
        'ORDER BY session_id ASC, entry_id ASC, sort_order ASC LIMIT 512',
        ['s1', 'e1', 'e1', 10],
      );
      expect(queueSeekPlan, contains('entry_id>?'));
    },
  );

  test(
    'loadAllSessions paginates multi-session queues past 512 rows without loss or duplication',
    () async {
      PlaybackSessionRecord largeSession(String id, int sortOrder) =>
          PlaybackSessionRecord(
            id: id,
            trackPath: '/$id/track_0.mp3',
            loopModeIndex: 0,
            volume: 1.0,
            positionMs: 0,
            durationMs: 1000,
            channelSwapEnabled: false,
            customQueueTracks: null,
            sortOrder: sortOrder,
            playbackQueue: PlaybackQueueRecord(
              name: 'Queue $id',
              entries: [
                for (var e = 0; e < 7; e++)
                  PlaybackQueueEntryRecord(
                    id: 'entry_${e.toString().padLeft(2, '0')}',
                    kind: 'folder',
                    title: 'Work $e',
                    tracks: [
                      for (var t = 0; t < 50; t++)
                        _playbackTrack('${id}_${e}_$t'),
                    ],
                  ),
              ],
            ),
          );

      await appDatabase.upsertSession(largeSession('session_a', 0));
      await appDatabase.upsertSession(largeSession('session_b', 1));

      final loaded = await appDatabase.loadAllSessions();
      expect(loaded.map((s) => s.id), ['session_a', 'session_b']);
      for (final session in loaded) {
        final entries = session.playbackQueue!.entries;
        expect(entries, hasLength(7));
        final paths = [
          for (final entry in entries)
            for (final track in entry.tracks) track.path,
        ];
        expect(paths, hasLength(350));
        expect(paths.toSet(), hasLength(350));
      }
    },
  );

  test(
    'v29 to v30 upgrade and restore migrates tracks, listening_history, work cards, and FTS5 losslessly',
    () async {
      final directory = await createTempTestDir('v29_to_v30_upgrade_');
      final legacyPath = '${directory.path}/v29.db';
      final legacy = await SqliteDatabase.open(legacyPath);
      await AppDatabase.createSchemaForTest(legacy);
      // Rebuild tracks, track child tables, listening_history, and
      // library_work_index in genuine Schema v29 layout.
      await legacy.execute('PRAGMA foreign_keys = OFF');
      for (final table in [
        'library_search_fts',
        'track_tags',
        'track_remote_metadata',
        'track_playback_state',
        'tracks',
        'listening_history',
        'library_work_index',
      ]) {
        await legacy.execute('DROP TABLE IF EXISTS $table');
      }
      await legacy.execute('''
        CREATE TABLE tracks (
          path TEXT PRIMARY KEY,
          display_name TEXT NOT NULL,
          group_key TEXT NOT NULL,
          group_title TEXT NOT NULL,
          group_subtitle TEXT NOT NULL,
          is_single INTEGER NOT NULL DEFAULT 0,
          is_video INTEGER NOT NULL DEFAULT 0,
          duration_ms INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await legacy.execute('''
        CREATE TABLE track_scan_info (
          path TEXT PRIMARY KEY,
          scanned_at_ms INTEGER,
          file_size_bytes INTEGER,
          modified_at_ms INTEGER,
          scan_generation INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await legacy.execute('''
        CREATE TABLE track_assets (
          path TEXT PRIMARY KEY,
          cover_cache_path TEXT,
          lyrics_path TEXT,
          manual_cover_path TEXT,
          remote_cover_url TEXT
        )
      ''');
      await legacy.execute('''
        CREATE TABLE track_playback_state (
          path TEXT PRIMARY KEY,
          last_played_position_ms INTEGER NOT NULL DEFAULT 0,
          last_played_at_ms INTEGER,
          progress_updated_at_ms INTEGER,
          is_favorite INTEGER NOT NULL DEFAULT 0,
          favorite_updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await legacy.execute('''
        CREATE TABLE track_remote_metadata (
          path TEXT PRIMARY KEY,
          remote_metadata_kind TEXT,
          remote_metadata_json TEXT
        )
      ''');
      await legacy.execute('''
        CREATE TABLE track_tags (
          path TEXT NOT NULL,
          tag TEXT NOT NULL,
          sort_order INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY(path, tag)
        )
      ''');
      await legacy.execute('''
        CREATE TABLE listening_history (
          work_key TEXT PRIMARY KEY,
          track_json TEXT NOT NULL,
          last_played_at_ms INTEGER NOT NULL,
          legacy_order INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await legacy.execute('''
        CREATE TABLE library_work_index (
          target_type TEXT NOT NULL,
          target_path TEXT NOT NULL,
          target_match_key TEXT NOT NULL,
          source_root TEXT NOT NULL,
          title TEXT NOT NULL,
          track_count INTEGER NOT NULL CHECK(track_count >= 0),
          duration_ms INTEGER NOT NULL CHECK(duration_ms >= 0),
          has_subtitle INTEGER NOT NULL,
          cover_path TEXT,
          thumbnail_path TEXT,
          source_fingerprint TEXT NOT NULL,
          preparation_version INTEGER NOT NULL,
          generation INTEGER NOT NULL,
          PRIMARY KEY(target_type, target_match_key)
        )
      ''');

      const trackPath = '/library/work1/01.mp3';
      await legacy.insert('tracks', {
        'path': trackPath,
        'display_name': '耳かきトラック',
        'group_key': '/library/work1',
        'group_title': 'Work 1',
        'group_subtitle': 'RJ999001',
        'is_single': 0,
        'is_video': 0,
        'duration_ms': 90000,
      });
      await legacy.insert('track_scan_info', {
        'path': trackPath,
        'scanned_at_ms': 1111,
        'file_size_bytes': 2222,
        'modified_at_ms': 3333,
        'scan_generation': 9,
      });
      await legacy.insert('track_assets', {
        'path': trackPath,
        'cover_cache_path': '/stale/cache.jpg',
        'lyrics_path': '/library/work1/01.lrc',
        'manual_cover_path': '/library/work1/cover.jpg',
        'remote_cover_url': 'https://example.com/cover.jpg',
      });
      await legacy.insert('track_playback_state', {
        'path': trackPath,
        'last_played_position_ms': 45000,
        'last_played_at_ms': 8888,
        'progress_updated_at_ms': 8889,
        'is_favorite': 1,
        'favorite_updated_at_ms': 8890,
      });
      await legacy.insert('track_remote_metadata', {
        'path': trackPath,
        'remote_metadata_kind': 'asmr.one',
        'remote_metadata_json': '{"workId":999001}',
      });
      await legacy.insert('track_tags', {
        'path': trackPath,
        'tag': '耳かき',
        'sort_order': 0,
      });
      await legacy.insert('audio_details', {
        'target_type': 'library_root_folder',
        'target_path': '/library/work1',
        'rj_code': 'RJ999001',
        'work_title': '癒しの耳かきASMR',
        'circle_name': 'テストサークル',
      });
      await legacy.insert('audio_detail_voice_actors', {
        'target_type': 'library_root_folder',
        'target_path': '/library/work1',
        'voice_actor': '花澤テスト',
        'sort_order': 0,
      });
      await legacy.insert('library_work_index', {
        'target_type': 'library_root_folder',
        'target_path': '/library/work1',
        'target_match_key': PathMatcher.equivalenceKey('/library/work1'),
        'source_root': '/library',
        'title': 'Work 1',
        'track_count': 1,
        'duration_ms': 90000,
        'has_subtitle': 1,
        'source_fingerprint': 'fp1',
        'preparation_version': 1,
        'generation': 1,
      });
      await legacy.insert('library_work_entries', {
        'target_type': 'library_root_folder',
        'target_match_key': PathMatcher.equivalenceKey('/library/work1'),
        'source_path': trackPath,
        'relative_path': '01.mp3',
        'parent_path': '',
        'name': '01.mp3',
        'kind': 'audio',
        'sort_order': 0,
        'duration_ms': 90000,
      });
      await legacy.insert('listening_history', {
        'work_key': 'rj:RJ999001',
        'track_json': jsonEncode(
          MusicTrack(
            path: trackPath,
            displayName: '耳かきトラック',
            groupKey: '/library/work1',
            groupTitle: 'Work 1',
            groupSubtitle: 'RJ999001',
            isSingle: false,
            duration: const Duration(seconds: 90),
            tags: const ['耳かき'],
            remoteMetadataKind: 'asmr.one',
            remoteMetadata: const {'workId': 999001},
            remoteCoverUrl: 'https://example.com/cover.jpg',
          ).toJson(),
        ),
        'last_played_at_ms': 8888,
        'legacy_order': 0,
      });
      await legacy.setVersion(29);
      await legacy.close();

      expect(
        await appDatabase.validateAndMigrateRestoreCandidate(legacyPath),
        29,
      );

      final migrated = await SqliteDatabase.open(legacyPath);
      addTearDown(migrated.close);
      await migrated.execute('PRAGMA foreign_keys = ON');
      final migratedDb = AppDatabase.test(migrated);

      expect(await migrated.getVersion(), AppDatabase.schemaVersion);
      final loadedTrack = (await migratedDb.loadAllTracks()).single;
      expect(loadedTrack.path, trackPath);
      expect(loadedTrack.scannedAt, DateTime.fromMillisecondsSinceEpoch(1111));
      expect(loadedTrack.fileSizeBytes, 2222);
      expect(loadedTrack.modifiedAt, DateTime.fromMillisecondsSinceEpoch(3333));
      expect(loadedTrack.lyricsPath, '/library/work1/01.lrc');
      expect(loadedTrack.manualCoverPath, '/library/work1/cover.jpg');
      expect(loadedTrack.coverCachePath, isNull); // cleared by portable flags
      expect(loadedTrack.lastPlayedPosition, const Duration(seconds: 45));
      expect(loadedTrack.isFavorite, isTrue);
      expect(loadedTrack.tags, const ['耳かき']);
      expect(loadedTrack.remoteMetadata, const {'workId': 999001});

      final card = (await migratedDb.loadLibraryWorkCards()).single;
      expect(card.firstTrack?.path, trackPath);
      expect(card.addedAtMs, 1111);
      expect(card.lastPlayedAtMs, 8888);

      final ftsMatches = await migratedDb.searchLibraryWorkTargets(
        requiredTerms: const ['耳かき', 'RJ999001'],
        optionalTerms: const ['花澤テスト'],
      );
      expect(ftsMatches, {('library_root_folder', '/library/work1')});

      final historyRow = (await migratedDb.loadListeningHistory()).single;
      expect(historyRow['display_name'], '耳かきトラック');
      expect(historyRow['group_title'], 'Work 1');
      expect(historyRow['remote_cover_url'], 'https://example.com/cover.jpg');
      expect(historyRow.containsKey('track_json'), isFalse);

      // Verify ON DELETE CASCADE removes child tables automatically.
      await migratedDb.deleteTracks([trackPath]);
      expect(await migrated.query('track_playback_state'), isEmpty);
      expect(await migrated.query('track_remote_metadata'), isEmpty);
      expect(await migrated.query('track_tags'), isEmpty);
    },
  );

  test(
    'FTS5 trigram search stays synced across work index and detail mutations',
    () async {
      await appDatabase.replaceLibraryWorkIndex([
        LibraryWorkIndexRecord(
          targetType: 'library_root_folder',
          targetPath: '/library/whisper',
          sourceRoot: '/library',
          title: 'Midnight Whisper',
          trackCount: 1,
          durationMs: 1000,
          hasSubtitle: false,
          sourceFingerprint: 'fp',
          generation: 1,
          entries: const [
            LibraryWorkEntryRecord(
              sourcePath: '/library/whisper/01_binaural.wav',
              relativePath: '01_binaural.wav',
              parentPath: '',
              name: '01_binaural.wav',
              kind: 'audio',
              durationMs: 1000,
            ),
          ],
        ),
      ]);

      final expectedTarget = (
        'library_root_folder',
        PathMatcher.normalize('/library/whisper'),
      );
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['binaural'],
          optionalTerms: const [],
        ),
        {expectedTarget},
      );
      // Terms shorter than 3 code points return null for full-tree fallback.
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['bi'],
          optionalTerms: const [],
        ),
        isNull,
      );

      await appDatabase.upsertAudioDetailRecord(
        AudioDetailRecord(
          targetType: 'library_root_folder',
          targetPath: '/library/whisper',
          rjCode: 'RJ010203',
          workTitle: '深夜の囁き',
          circleName: '静寂堂',
          cardCoverSelected: false,
          voiceActors: const ['佐倉テスト'],
          tags: const ['囁き', 'バイノーラル'],
        ),
      );
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['RJ010203', 'バイノーラル'],
          optionalTerms: const [],
        ),
        {expectedTarget},
      );

      await appDatabase.deleteAudioDetailRecord(
        targetType: 'library_root_folder',
        targetPath: '/library/whisper',
      );
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['RJ010203'],
          optionalTerms: const [],
        ),
        isEmpty,
      );
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['Midnight'],
          optionalTerms: const [],
        ),
        {expectedTarget},
      );
      await appDatabase.replaceLibraryWorkIndex(
        const [],
        removedTargets: [expectedTarget],
      );
      expect(
        await appDatabase.searchLibraryWorkTargets(
          requiredTerms: const ['Midnight'],
          optionalTerms: const [],
        ),
        isEmpty,
      );
      expect(await db.query('library_search_fts_keys'), isEmpty);
    },
  );

  test(
    'v30 to v31 upgrade and restore creates source_path index and backfills FTS5 key lookup',
    () async {
      final directory = await createTempTestDir('v30_to_v31_upgrade_');
      final legacyPath = '${directory.path}/v30.db';
      final legacy = await SqliteDatabase.open(legacyPath);
      await AppDatabase.createSchemaForTest(legacy);
      final legacyAppDb = AppDatabase.test(legacy);

      final trackPath = PathMatcher.normalize('/library/work_v30/01.mp3');
      await legacyAppDb.upsertTracks([
        MusicTrack(
          path: trackPath,
          displayName: 'Track 01',
          groupKey: '/library/work_v30',
          groupTitle: 'Work V30',
          groupSubtitle: 'RJ303030',
          isSingle: false,
          duration: const Duration(minutes: 3),
        ),
      ]);
      await legacyAppDb.replaceLibraryWorkIndex([
        LibraryWorkIndexRecord(
          targetType: 'library_root_folder',
          targetPath: '/library/work_v30',
          sourceRoot: '/library',
          title: 'Work V30 Whisper',
          trackCount: 1,
          durationMs: 180000,
          hasSubtitle: false,
          sourceFingerprint: 'fp-v30',
          entries: [
            LibraryWorkEntryRecord(
              sourcePath: trackPath,
              relativePath: '01.mp3',
              parentPath: '',
              name: '01.mp3',
              kind: 'audio',
              durationMs: 180000,
            ),
          ],
        ),
      ]);

      // Simulate a genuine v30 database without v31's index and lookup table.
      await legacy.execute('DROP INDEX idx_library_work_entries_source_path');
      await legacy.execute('DROP TABLE library_search_fts_keys');
      await legacy.setVersion(30);
      await legacy.close();

      expect(
        await appDatabase.validateAndMigrateRestoreCandidate(legacyPath),
        30,
      );

      final migrated = await SqliteDatabase.open(legacyPath);
      addTearDown(migrated.close);
      final migratedDb = AppDatabase.test(migrated);

      expect(await migrated.getVersion(), AppDatabase.schemaVersion);
      final indexes = (await migrated.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      )).map((row) => row['name']).toSet();
      expect(indexes, contains('idx_library_work_entries_source_path'));

      final ftsRows = await migrated.rawQuery(
        'SELECT rowid, target_type, target_match_key FROM library_search_fts',
      );
      final keyRows = await migrated.query('library_search_fts_keys');
      expect(keyRows, hasLength(1));
      expect(keyRows.single['fts_rowid'], ftsRows.single['rowid']);
      expect(keyRows.single['target_type'], ftsRows.single['target_type']);
      expect(
        keyRows.single['target_match_key'],
        ftsRows.single['target_match_key'],
      );

      // Incremental FTS5 update and deletion must stay synchronized via rowid.
      final expectedTarget = (
        'library_root_folder',
        PathMatcher.normalize('/library/work_v30'),
      );
      await migratedDb.upsertAudioDetailRecord(
        AudioDetailRecord(
          targetType: 'library_root_folder',
          targetPath: '/library/work_v30',
          rjCode: 'RJ303030',
          workTitle: 'Updated Title',
          circleName: 'Circle V31',
          cardCoverSelected: false,
          voiceActors: const ['VA One'],
          tags: const ['TagAlpha'],
        ),
      );
      expect(
        await migratedDb.searchLibraryWorkTargets(
          requiredTerms: const ['RJ303030', 'TagAlpha'],
          optionalTerms: const [],
        ),
        {expectedTarget},
      );
      expect(await migrated.query('library_search_fts_keys'), hasLength(1));

      await migratedDb.replaceLibraryWorkIndex(
        const [],
        removedTargets: [expectedTarget],
      );
      expect(
        await migratedDb.searchLibraryWorkTargets(
          requiredTerms: const ['Whisper'],
          optionalTerms: const [],
        ),
        isEmpty,
      );
      expect(await migrated.query('library_search_fts_keys'), isEmpty);
    },
  );

  test(
    'updateTrackPlaybackHistory and FTS5 rowid delete avoid table scans in EXPLAIN QUERY PLAN',
    () async {
      final trackPath = PathMatcher.normalize('/library/plan_work/01.mp3');
      final track = MusicTrack(
        path: trackPath,
        displayName: '01.mp3',
        groupKey: '/library/plan_work',
        groupTitle: 'Plan Work',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(minutes: 2),
      );
      await appDatabase.upsertTracks([track]);
      await appDatabase.replaceLibraryWorkIndex([
        LibraryWorkIndexRecord(
          targetType: 'library_root_folder',
          targetPath: '/library/plan_work',
          sourceRoot: '/library',
          title: 'Plan Work',
          trackCount: 1,
          durationMs: 120000,
          hasSubtitle: false,
          sourceFingerprint: 'fp-plan',
          entries: [
            LibraryWorkEntryRecord(
              sourcePath: trackPath,
              relativePath: '01.mp3',
              parentPath: '',
              name: '01.mp3',
              kind: 'audio',
              durationMs: 120000,
            ),
          ],
        ),
      ]);

      final updatePlanRows = await db.rawQuery(
        '''
        EXPLAIN QUERY PLAN
        UPDATE library_work_index
        SET last_played_at_ms = CASE
          WHEN last_played_at_ms IS NULL OR last_played_at_ms < ?
          THEN ?
          ELSE last_played_at_ms END
        WHERE (target_type, target_match_key) IN (
          SELECT target_type, target_match_key
          FROM library_work_entries
          WHERE source_path = ?
        )
        ''',
        [5000, 5000, trackPath],
      );
      final updatePlan = updatePlanRows
          .map((row) => row['detail'] as String)
          .join(' | ');
      expect(updatePlan, contains('idx_library_work_entries_source_path'));
      expect(updatePlan, isNot(contains('SCAN library_work_index')));
      expect(updatePlan, isNot(contains('SCAN library_work_entries')));

      // Verify runtime behavior of updateTrackPlaybackHistory.
      final playedAt = DateTime.fromMillisecondsSinceEpoch(987654);
      await appDatabase.updateTrackPlaybackHistory([
        track.copyWith(
          lastPlayedAt: playedAt,
          lastPlayedPosition: const Duration(seconds: 30),
        ),
      ]);
      final card = (await appDatabase.loadLibraryWorkCards()).single;
      expect(card.lastPlayedAtMs, 987654);

      // Verify FTS5 key lookup uses its covering index without table scan.
      final ftsKeyPlanRows = await db.rawQuery(
        'EXPLAIN QUERY PLAN '
        'SELECT fts_rowid FROM library_search_fts_keys '
        'WHERE target_type = ? AND target_match_key IN (?, ?)',
        ['library_root_folder', 'k1', 'k2'],
      );
      final ftsKeyPlan = ftsKeyPlanRows
          .map((row) => row['detail'] as String)
          .join(' | ');
      expect(ftsKeyPlan, contains('USING COVERING INDEX'));
      expect(ftsKeyPlan, isNot(contains('SCAN library_search_fts_keys')));

      final ftsDeletePlanRows = await db.rawQuery(
        'EXPLAIN QUERY PLAN '
        'DELETE FROM library_search_fts WHERE rowid IN (?, ?)',
        [1, 2],
      );
      final ftsDeletePlan = ftsDeletePlanRows
          .map((row) => row['detail'] as String)
          .join(' | ');
      expect(ftsDeletePlan, contains('VIRTUAL TABLE INDEX 1:'));
    },
  );
}

const _v17RetiredIndexes = {
  'idx_tracks_group_key': 'tracks(group_key)',
  'idx_tracks_display_name': 'tracks(display_name)',
  'idx_tracks_last_played_at': 'track_playback_state(last_played_at_ms)',
  'idx_tracks_favorite': 'track_playback_state(is_favorite)',
  'idx_track_remote_kind': 'track_remote_metadata(remote_metadata_kind)',
  'idx_track_tags_tag': 'track_tags(tag)',
  'idx_library_entries_library': 'library_entries(library_path)',
  'idx_library_entries_state': 'library_entries(library_path, state)',
};

Future<void> _restoreV17Indexes(Database db) async {
  await db.execute('DROP INDEX idx_library_entries_path');
  await db.execute('DROP INDEX idx_listening_history_recent');
  await db.execute(
    'CREATE INDEX idx_listening_history_recent '
    'ON listening_history(last_played_at_ms DESC, work_key)',
  );
  for (final entry in _v17RetiredIndexes.entries) {
    await db.execute('CREATE INDEX ${entry.key} ON ${entry.value}');
  }
}

Future<void> _expectV18Indexes(Database db) async {
  final indexes = await db.query(
    'sqlite_master',
    columns: ['name'],
    where: 'type = ?',
    whereArgs: ['index'],
  );
  expect(
    indexes
        .map((row) => row['name'])
        .toSet()
        .intersection(_v17RetiredIndexes.keys.toSet()),
    isEmpty,
  );
  final historyPlan = await db.rawQuery(
    'EXPLAIN QUERY PLAN SELECT * FROM listening_history '
    'ORDER BY last_played_at_ms DESC, legacy_order, work_key LIMIT 50',
  );
  final details = historyPlan.map((row) => row['detail']).join(' ');
  expect(details, contains('idx_listening_history_recent'));
  expect(details, isNot(contains('TEMP B-TREE')));
  final libraryPlan = await db.rawQuery(
    'EXPLAIN QUERY PLAN SELECT * FROM library_entries WHERE path IN (?, ?)',
    ['/one.mp3', '/two.mp3'],
  );
  expect(
    libraryPlan.map((row) => row['detail']).join(' '),
    contains('SEARCH library_entries USING INDEX idx_library_entries_path'),
  );
}

Future<void> _setRestoreSchemaVersion(Database db, int version) async {
  if (version < 27) {
    for (final index in [
      'idx_library_work_entries_order',
      'idx_library_entries_excluded',
      'idx_asmr_work_lists_work_id',
      'idx_asmr_work_voice_actors_order',
      'idx_asmr_work_tags_order',
      'idx_track_tags_track_order',
      'idx_audio_details_rj_code',
      'idx_audio_details_listen_status',
      'idx_track_playback_sync_active',
    ]) {
      await db.execute('DROP INDEX IF EXISTS $index');
    }
  }
  if (version < 22) {
    for (final table in [
      'sync_track_states',
      'sync_listening_day_ledger',
      'sync_listening_work_ledger',
      'sync_deleted_time_segments',
    ]) {
      await db.execute('DROP TABLE IF EXISTS $table');
    }
  }
  if (version < 21) {
    for (final column in [
      'listen_status',
      'user_rating',
      'review_text',
      'review_updated_at_ms',
    ]) {
      await db.execute('ALTER TABLE audio_details DROP COLUMN $column');
      await db.execute('ALTER TABLE asmr_works DROP COLUMN $column');
    }
    for (final column in [
      'progress',
      'user_rating',
      'review_text',
      'has_review_payload',
    ]) {
      await db.execute('ALTER TABLE asmr_sync_operations DROP COLUMN $column');
    }
  }
  if (version < 19) {
    await db.execute('DROP INDEX idx_queue_work_path_match');
    await db.execute('DROP INDEX idx_queue_track_path_match');
    for (final table in [
      'playback_queue_entries',
      'playback_queue_entry_tracks',
    ]) {
      await db.execute('ALTER TABLE $table DROP COLUMN path_match_key');
    }
  }
  if (version == 17) await _restoreV17Indexes(db);
  if (version < 17) {
    await db.execute(
      'ALTER TABLE session_audio_effects DROP COLUMN front_back',
    );
  }
  if (version < 15) {
    for (final table in [
      'asmr_works',
      'asmr_work_lists',
      'asmr_work_tags',
      'asmr_work_voice_actors',
    ]) {
      var sql =
          (await db.rawQuery('SELECT sql FROM sqlite_master WHERE name = ?', [
                table,
              ])).single['sql']!
              as String;
      if (table == 'asmr_works') {
        sql = sql
            .replaceFirst('work_key TEXT PRIMARY KEY,', '')
            .replaceFirst('resources_json TEXT,', '')
            .replaceFirst('id INTEGER NOT NULL,', 'id INTEGER PRIMARY KEY,');
      } else {
        sql = sql.replaceFirst(
          'work_id TEXT NOT NULL',
          'work_id INTEGER NOT NULL',
        );
      }
      await db.execute('DROP TABLE $table');
      await db.execute(sql);
    }
  }
  if (version < 14) {
    for (final table in [
      'listening_days',
      'listening_work_days',
      'listening_history',
      'listening_imports',
    ]) {
      await db.execute('DROP TABLE $table');
    }
  }
  if (version < 12) {
    await db.execute('DROP INDEX idx_time_segment_labels_match');
    await db.execute(
      'ALTER TABLE time_segment_labels DROP COLUMN track_match_key',
    );
  }
  if (version < 8 && version >= 7) {
    await db.execute(
      'ALTER TABLE sessions ADD COLUMN retain_in_now_playing INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (version < 7) {
    await db.execute('ALTER TABLE sessions DROP COLUMN is_temporary');
  }
  if (version < 6) {
    await db.execute('DROP TABLE audio_detail_voice_actors');
    await db.execute('DROP TABLE audio_detail_tags');
    for (final column in ['voice_actors_json', 'tags_json']) {
      await db.execute(
        "ALTER TABLE audio_details ADD COLUMN $column TEXT NOT NULL DEFAULT '[]'",
      );
    }
  }
  for (final (introduced, column) in [
    (2, 'card_cover_path'),
    (3, 'duration_ms'),
    (4, 'card_cover_selected'),
  ]) {
    if (version < introduced) {
      await db.execute('ALTER TABLE audio_details DROP COLUMN $column');
    }
  }
  await db.setVersion(version);
}

AsmrWork _asmrWork(
  int id,
  String title, {
  bool isFavorite = false,
  List<String> voiceActors = const <String>[],
  List<String> tags = const <String>[],
}) {
  return AsmrWork(
    id: id,
    title: title,
    circleName: 'Circle',
    sourceId: 'RJ${id.toString().padLeft(6, '0')}',
    sourceType: 'asmr',
    sourceUrl: '',
    coverUrl: '',
    thumbnailUrl: '',
    mainCoverUrl: '',
    releaseDate: null,
    createDate: null,
    duration: Duration.zero,
    dlCount: 0,
    reviewCount: 0,
    rating: 0,
    voiceActors: voiceActors,
    tags: tags,
    isFavorite: isFavorite,
  );
}

const _sessionTables = [
  'sessions',
  'session_playback_state',
  'session_audio_effects',
  'session_eq_bands',
  'playback_queues',
  'playback_queue_entries',
  'playback_queue_entry_tracks',
];

MusicTrack _playbackTrack(String id) => MusicTrack(
  path: '/playback/$id.mp3',
  displayName: id,
  groupKey: '/playback',
  groupTitle: 'Playback',
  groupSubtitle: '',
  isSingle: true,
);

PersistedPlaybackSession _playbackSession(
  String id, {
  int positionMs = 1200,
  double volume = 0.8,
  double speed = 1.2,
  PlaybackQueueDefinition? queue,
  List<MusicTrack>? customTracks,
  AudioEffectsState? effects,
}) => PersistedPlaybackSession(
  id: id,
  trackPath: '/playback/$id.mp3',
  loopModeIndex: 1,
  volume: volume,
  speed: speed,
  positionMs: positionMs,
  durationMs: 10000,
  customQueueTracks: customTracks,
  playbackQueue:
      queue ??
      PlaybackQueueDefinition(
        name: 'Queue $id',
        entries: [
          PlaybackQueueEntry(
            id: 'entry_$id',
            kind: PlaybackQueueEntryKind.track,
            title: id,
            tracks: [_playbackTrack(id), _playbackTrack(id)],
          ),
        ],
      ),
  currentQueueIndex: 1,
  channelSwapEnabled: true,
  audioEffects:
      effects ??
      AudioEffectsState(
        eqEnabled: true,
        eqBandLevels: const {1000: 2.5},
        panning: 0.3,
        frontBack: -0.6,
      ),
  sortOrder: id == 'b' ? 1 : 0,
  createdAtMs: 1000,
);

Future<Map<String, List<Map<String, Object?>>>> _sessionTableRows(
  Database db,
  String id,
) async => {
  for (final table in _sessionTables)
    table: await db.rawQuery(
      'SELECT rowid, * FROM $table WHERE ${table == 'sessions' ? 'id' : 'session_id'} = ? ORDER BY rowid',
      [id],
    ),
};

Future<void> _forbidSessionWrites(
  Database db,
  String id,
  Iterable<String> tables,
) async {
  for (final table in tables) {
    final column = table == 'sessions' ? 'id' : 'session_id';
    for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
      final row = operation == 'DELETE' ? 'OLD' : 'NEW';
      await db.execute('''
        CREATE TEMP TRIGGER guard_${id}_${table}_$operation BEFORE $operation ON $table
        WHEN $row.$column = '$id'
        BEGIN SELECT RAISE(ABORT, 'protected session row'); END
      ''');
    }
  }
}

class _UnreadQueue extends Fake implements PlaybackQueueDefinition {}

class _UnreadTracks extends Fake implements List<MusicTrack> {}
