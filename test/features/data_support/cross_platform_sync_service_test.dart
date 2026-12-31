import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/cross_platform_media_identity.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/time_segment_label.dart';
import 'package:doujin_audio/core/network/webdav_client.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/asmr/application/asmr_auth_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_preferences.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_tag_interest.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/data_support/application/data_backup_service.dart';
import 'package:doujin_audio/features/data_support/domain/cross_platform_sync_models.dart';
import 'package:doujin_audio/core/platform/update_platform_service.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_store.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_collection_store.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_cross_platform_sync_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, int> _daysMap(List<Map<String, Object?>> rows) => <String, int>{
  for (final row in rows)
    row['date']! as String: (row['milliseconds']! as num).toInt(),
};

void main() {
  late Directory tempDir;


  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('doujin_cross_sync_test_');
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.init();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<AppDatabase> makeDatabase(String name) async {
    final raw = await SqliteDatabase.open(
      '${tempDir.path}/$name.db',
    );
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    return AppDatabase.test(raw);
  }

  Future<(AppDatabase, AppDatabase)> openPair(String windows, String android) async {
    final win = await SqliteDatabase.open('${tempDir.path}/$windows');
    final androidDb = await SqliteDatabase.open('${tempDir.path}/$android');
    addTearDown(() async {
      await win.close();
      await androidDb.close();
    });
    await AppDatabase.createSchemaForTest(win);
    await AppDatabase.createSchemaForTest(androidDb);
    return (AppDatabase.test(win), AppDatabase.test(androidDb));
  }

  CrossPlatformSyncService syncService(AppDatabase db, [WebDavClient? client]) {
    final service = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: db),
      webDavClientFactory: client == null
          ? null
          : ({required baseUri, username, password}) => client,
    );
    addTearDown(service.dispose);
    return service;
  }

  test('manual LAN sync isolates failures and coalesces repeated requests', () async {
    final service = syncService(await makeDatabase('manual-lan'));
    final pending = Completer<CrossPlatformSyncSummary>();
    final run = service.syncNow(lanSources: {
      'offline': () async => throw StateError('offline'),
      'ready': () => pending.future,
    });
    expect(service.isSyncing, isTrue);
    expect(service.syncNow(), same(run));
    pending.complete(const CrossPlatformSyncSummary(
      trackStatesMerged: 2, listeningDaysUpdated: 1, timeSegmentsMerged: 3,
      interestsChanged: false, peersMerged: 1,
    ));
    final result = (await run).single;
    expect(result, same(service.lastLan));
    expect(result.failedSources, {'offline'});
    expect(result.mergedCount, 6);
    expect(service.lastWebDav, isNull);
    expect(service.isSyncing, isFalse);
  });

  test('malformed sync rows and ledger values fail the entire payload', () {
    final invalid = throwsA(
      isA<FormatException>().having((e) => e.message, 'message', 'invalid_sync_payload'),
    );
    for (final fields in <Map<String, Object?>>[
      for (final key in ['tracks', 'history', 'timeSegments', 'workStates'])
        {key: [null]},
      {'deviceDayLedger': {'d': {'day': '10'}}},
      {'deviceWorkDayLedger': {'d': {'day': {'work': false}}}},
      {'tracks': [{'workKey': 'w', 'relativePath': 'a', 'positionMs': '1'}]},
      {'history': [{'workKey': 'w', 'lastPlayedAtMs': false}]},
      {'timeSegments': [{'id': 's', 'workKey': 'w', 'relativePath': 'a', 'startMs': <Object?>[]}]},
      {'workStates': [{'workKey': 'w', 'tags': 1}]},
    ]) {
      expect(
        () => CrossPlatformSyncBundle.fromPayloadJson({
          'format': CrossPlatformSyncBundle.formatMagic,
          'formatVersion': 1,
          'deviceId': 'device',
          'exportedAt': '2026-01-01',
          ...fields,
        }),
        invalid,
        reason: fields.toString(),
      );
    }
    expect(() => SyncWorkStateEntry.fromJson({'workKey': 'w', 'rating': 'bad'}), invalid);
  });

  test('removing a custom color alone counts as a portable change', () async {
    final (source, target) = await openPair('theme.db', 'target.db');
    DataBackupService backup(AppDatabase db) => DataBackupService(
      database: db,
      accountStore: _MemoryAsmrTokenStore(),
      appVersionProvider: _testSyncAppVersion,
      supportDirectoryProvider: () async => tempDir,
      platformName: 'windows',
    );
    await AppPreferences.setString('appThemeColor', 'indigo');
    final file = await backup(source).exportBackup('${tempDir.path}/theme.dabackup');
    await AppPreferences.setInt('customThemeColor', 123);
    final sync = syncService(target);
    Future<BackupMergeResult> merge() => backup(target).mergeBackup(
      file.path,
      syncService: sync,
      syncAccountAndPortableSettings: true,
    );
    expect((await merge()).portableSettingsSynced, isTrue);
    expect(AppPreferences.getIntSync('customThemeColor'), isNull);
    expect((await merge()).portableSettingsSynced, isFalse);
  });

  test('disposing during sync finishes active work and rejects queued work', () async {
    final db = await makeDatabase('dispose');
    final service = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: db),
    );
    final started = Completer<void>();
    service.addListener(() {
      if (service.isSyncing && !started.isCompleted) started.complete();
    });
    final active = service.exportSyncBytes();
    final queued = expectLater(service.exportSyncBytes(), throwsStateError);
    await started.future;
    service.dispose();
    expect(await active, isNotEmpty);
    await queued;
  });

  final track = MusicTrack(
    path: 'D:/voice/RJ123456/01.wav',
    displayName: '01',
    groupKey: 'D:/voice/RJ123456',
    groupTitle: 'RJ123456',
    groupSubtitle: '',
    isSingle: false,
  );

  test(
    'collection exchange merges independent edits and keeps bindings local',
    () async {
      final a = await makeDatabase('collection-a');
      final b = await makeDatabase('collection-b');
      final source = SqliteCollectionStore(a);
      final target = SqliteCollectionStore(b);
      final first = syncService(a);
      final second = syncService(b);
      await source.write(const [
        CollectionRow(
          kind: 'group',
          id: 'g',
          data: {'name': 'Sleep', 'created': '1'},
        ),
        CollectionRow(
          kind: 'binding',
          id: 'local:1',
          data: {'path': 'content://device/root', 'type': 'libraryRootFolder'},
        ),
        CollectionRow(
          kind: 'item',
          id: 'g:local:1',
          data: {
            'group': 'g',
            'work': 'local:1',
            'title': 'Local',
            'source': 'local',
            'code': 'RJ111111',
            'created': '2',
            'path': 'content://device/root',
          },
        ),
        CollectionRow(
          kind: 'item',
          id: 'g:online:2',
          data: {
            'group': 'g',
            'work': 'online:2',
            'title': 'Online',
            'source': 'online',
            'onlineId': '2',
            'created': '3',
            'resources':
                '[{"source":"asmrOne","id":"2","url":"https://ephemeral"}]',
          },
        ),
      ], []);
      final initial = await first.exportSyncBytes();
      final payload = CrossPlatformSyncService.decodeSyncBytes(initial).toPayloadJson();
      expect(jsonEncode(payload), isNot(contains('content://device')));
      expect(jsonEncode(payload), isNot(contains('ephemeral')));
      final notification = target.changes.first;
      final summary = await second.importSyncBytes(initial);
      await notification.timeout(const Duration(seconds: 3));
      expect(summary.collectionsMerged, 3);
      // Simulate an old client having inferred a local copy from the RJ code.
      await target.write(const [
        CollectionRow(
          kind: 'binding',
          id: 'local:1',
          data: {'path': 'C:/copy', 'type': 'libraryRootFolder'},
        ),
      ], []);
      expect((await source.read()).where((r) => r.kind == 'binding'), hasLength(1));
      expect(summary.hasChanges, isTrue);
      expect(
        (await target.read()).map((row) => row.kind),
        unorderedEquals(['group', 'item', 'item']),
      );
      await target.write(
        const [
          CollectionRow(kind: 'groupOrder', id: 'g', data: {'rank': '5'}),
        ],
        [(kind: 'item', id: 'g:local:1')],
      );
      await source.write(const [
        CollectionRow(
          kind: 'group',
          id: 'g',
          data: {'name': 'Renamed', 'created': '1'},
        ),
      ], []);
      await first.importSyncBytes(await second.exchangeSyncBytes(await first.exportSyncBytes()));
      expect((await second.importSyncBytes(initial)).collectionsMerged, 0);
      for (final store in [source, target]) {
        final rows = await store.read();
        expect(rows.singleWhere((r) => r.kind == 'group').data['name'], 'Renamed');
        expect(rows.singleWhere((r) => r.kind == 'groupOrder').data['rank'], '5');
        expect(rows.singleWhere((r) => r.kind == 'item').data['title'], 'Online');
      }
      final legacy = CrossPlatformSyncBundle.fromPayloadJson(payload..remove('collections'));
      expect((await second.applySyncBundle(legacy)).collectionsMerged, 0);
      expect((await target.read()).length, 3);
    },
  );

  test(
    'WebDAV publishes collection-only edits but never local bindings',
    () async {
      final database = await makeDatabase('collections-dav');
      final peer = await makeDatabase('collections-peer');
      final store = SqliteCollectionStore(database);
      await SqliteCollectionStore(peer).write(const [
        CollectionRow(
          kind: 'group',
          id: 'group',
          data: {'name': 'Peer', 'created': '1'},
        ),
      ], []);
      final baseUri = Uri.parse('https://dav.example.test/collections/');
      final client = _RecordingWebDavUploads(
        baseUri,
        peerBytes: await syncService(peer).exportSyncBytes(),
      );
      final service = syncService(database, client);
      await service.setWebDavSyncEnabled(true);
      Future<CrossPlatformSyncSummary?> sync() => service.syncWithWebDav(
        resolveSources: () => [
          (
            id: 'dav',
            baseUri: baseUri,
            username: 'reader',
            password: null,
            allowInsecureTls: false,
          ),
        ],
      );
      expect((await sync())?.collectionsMerged, 1);
      expect(client.uploadCount, 1);
      await store.write(const [
        CollectionRow(
          kind: 'binding',
          id: 'local:one',
          data: {'path': 'C:/private'},
        ),
      ], []);
      await sync();
      expect(client.uploadCount, 1);
      await store.write([], [(kind: 'group', id: 'group')]);
      await sync();
      expect(client.uploadCount, 2);
      final bundle = CrossPlatformSyncService.decodeSyncBytes(client.uploads.values.single);
      expect(bundle.collections.single.data, isNull);
      expect(bundle.collections.single.kind, 'group');
    },
  );

  test(
    'WebDAV preserves an interest edit saved while a peer file is downloading',
    () async {
      final peerDatabase = await makeDatabase('peer-interests');
      final localDatabase = await makeDatabase('local-interests');
      final peerStore = AsmrPreferencesStore(
        repository: SqliteAsmrRepository(database: peerDatabase),
      );
      final localStore = AsmrPreferencesStore(
        repository: SqliteAsmrRepository(database: localDatabase),
      );
      final peerPrefs = AsmrTagPreferences();
      final peerKey = peerPrefs.resolve('Peer selection');
      peerPrefs.setInterested(peerKey, true);
      await peerStore.saveTagPreferences(peerPrefs);

      final baseUri = Uri.parse('https://dav.example.test/audio/');
      final client = _PausedPeerWebDav(baseUri, await syncService(peerDatabase).exportSyncBytes());
      final service = syncService(localDatabase, client);
      await service.setWebDavSyncEnabled(true);
      final syncing = service.syncWithWebDav(
        resolveSources: () => [
          (
            id: 'dav',
            baseUri: baseUri,
            username: 'reader',
            password: null,
            allowInsecureTls: false,
          ),
        ],
      );

      await client.getStarted.future.timeout(const Duration(seconds: 5));
      final localPrefs = (await localStore.loadAllInterestPreferences()).tags;
      final localKey = localPrefs.resolve('Local exclusion');
      localPrefs.setExcluded(localKey, true);
      await localStore.saveTagPreferences(localPrefs);
      expect((await localStore.loadAllInterestPreferences()).tags.excluded, contains(localKey));
      client.finishGet.complete();

      await syncing;
      final merged = (await localStore.loadAllInterestPreferences()).tags;
      expect(merged.manualInterests, contains(peerKey));
      expect(merged.excluded, contains(localKey));
    },
  );

  test('large sync writes roll back together if a later batch fails', () async {
    final raw = await SqliteDatabase.open(
      '${tempDir.path}/atomic.db',
    );
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    await raw.execute('''
      CREATE TRIGGER reject_last_sync_track BEFORE INSERT ON sync_track_states
      WHEN NEW.relative_path = 'last.wav'
      BEGIN SELECT RAISE(ABORT, 'late sync failure'); END
    ''');
    final sync = syncService(AppDatabase.test(raw));
    final bundle = CrossPlatformSyncBundle(
      formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
      deviceId: 'peer',
      deviceName: 'PC',
      platform: 'windows',
      exportedAt: DateTime.utc(2026, 12),
      tracks: [
        for (var i = 0; i <= 260; i++)
          SyncTrackStateEntry(
            workKey: 'rj:RJ123456',
            relativePath: i == 260 ? 'last.wav' : '$i.wav',
            positionMs: 1000,
            lastPlayedAtMs: 2000,
            isFavorite: false,
            favoriteUpdatedAtMs: 0,
            updatedAtMs: 2000,
          ),
      ],
      deviceDayLedger: const {},
      deviceWorkDayLedger: const {},
      history: const [],
      timeSegments: const [],
      deletedTimeSegments: const {},
      interests: const {},
    );

    await expectLater(sync.applySyncBundle(bundle), throwsA(isA<DatabaseException>()));
    expect(await raw.query('sync_track_states'), isEmpty);

    await raw.execute('DROP TRIGGER reject_last_sync_track');
    final result = await sync.applySyncBundle(bundle);
    expect(result.trackStatesMerged, 261);
    expect(await raw.query('sync_track_states'), hasLength(261));
  });

  test(
    'exports a legacy label for an unplayed track in a large catalog',
    () async {
      final database = await makeDatabase('unplayed-label');
      await database.insertTracks([
        track,
        for (var index = 0; index < 260; index++)
          MusicTrack(
            path: 'D:/voice/RJ123456/unplayed-$index.wav',
            displayName: 'unplayed-$index',
            groupKey: track.groupKey,
            groupTitle: track.groupTitle,
            groupSubtitle: track.groupSubtitle,
            isSingle: track.isSingle,
          ),
      ]);
      await database.upsertTimeSegmentLabel(
        const TimeSegmentLabelRecord(
          id: 'unplayed-label',
          trackKey: r'd:\VOICE\RJ123456\01.wav',
          name: 'First section',
          startMs: 10,
          endMs: 100,
          colorValue: 0xFF42A5F5,
          createdAtMs: 100,
          updatedAtMs: 100,
        ),
      );

      final bytes = await syncService(database).exportSyncBytes();
      final bundle = CrossPlatformSyncService.decodeSyncBytes(bytes);
      expect(bundle.tracks, isEmpty);
      expect(bundle.timeSegments.single.workKey, 'rj:RJ123456');
      expect(bundle.timeSegments.single.relativePath, '01.wav');
    },
  );

  test(
    'late catalog scan restores paused seeks without changing recency',
    () async {
      final source = await makeDatabase('paused');
      final target = await makeDatabase('late-scan');
      final a = syncService(source);
      final b = syncService(target);
      final original = track.copyWith(
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(5000),
        lastPlayedPosition: const Duration(seconds: 10),
        isFavorite: true,
      );
      await source.insertTracks([original]);
      final beforeSeek = await a.exportSyncBytes();
      await b.importSyncBytes(beforeSeek);
      final moved = original.copyWith(lastPlayedPosition: const Duration(milliseconds: 10500));
      await source.updateTrackPlaybackHistory([moved]);
      final afterSeek = await a.exportSyncBytes();
      expect((await b.importSyncBytes(afterSeek)).trackStatesMerged, 1);
      final restored = target.restoredPlayback.first;
      await target.commitLibraryBatch(
        tracks: [track],
        entries: [],
        catalogSettings: {},
      );
      expect(await restored, {track.path});
      final actual = (await target.loadTrackDetail(track.path))!;
      expect(actual.lastPlayedAt, original.lastPlayedAt);
      expect(actual.lastPlayedPosition, moved.lastPlayedPosition);
      expect(actual.isFavorite, isTrue);
      await b.importSyncBytes(beforeSeek);
      await target.upsertCatalogTracks([track]);
      expect(
        (await target.loadTrackDetail(track.path))!.lastPlayedPosition,
        moved.lastPlayedPosition,
      );
      await source.updateTrackPlaybackHistory([
        original.copyWith(lastPlayedPosition: Duration.zero),
      ]);
      await b.importSyncBytes(await a.exportSyncBytes());
      expect((await target.loadTrackDetail(track.path))!.lastPlayedPosition, Duration.zero);
    },
  );

  test('v28 upgrade retains old playback and accepts paused seeks', () async {
    final raw = await SqliteDatabase.open('${tempDir.path}/old.db');
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    final db = AppDatabase.test(raw);
    await db.insertTracks([
      track.copyWith(
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(5000),
        lastPlayedPosition: const Duration(seconds: 12),
      ),
    ]);
    await raw.execute('DROP INDEX idx_track_playback_sync_active');
    for (final table in ['track_playback_state', 'sync_track_states']) {
      await raw.execute('ALTER TABLE $table DROP COLUMN progress_updated_at_ms');
    }
    await AppDatabase.upgradeSchemaForTest(raw, 28, AppDatabase.schemaVersion);
    final service = syncService(db);
    final entry = CrossPlatformSyncService.decodeSyncBytes(
      await service.exportSyncBytes(),
    ).tracks.single;
    expect(entry.progressVersion, 5000);
    expect(entry.positionMs, 12000);
    await db.updateTrackPlaybackHistory([
      (await db.loadTrackDetail(
        track.path,
      ))!.copyWith(lastPlayedPosition: Duration.zero),
    ]);
    expect(
      CrossPlatformSyncService.decodeSyncBytes(
        await service.exportSyncBytes(),
      ).tracks.single.progressVersion,
      greaterThan(5000),
    );
  });

  test('history omits device paths and reports history-only changes', () async {
    final source = await makeDatabase('history-privacy');
    final target = await makeDatabase('history-status');
    final a = syncService(source);
    final b = syncService(target);
    final subtitles = [
      r'C:\Users\Listener\Audio',
      r'\\nas\private',
      'file:///private',
      'content://docs/tree/1',
      '/sdcard/private',
      'Circle',
    ];
    for (final (i, subtitle) in subtitles.indexed) {
      await source.restoreListeningHistoryEntry(
        ListeningWorkRecord(
          workKey: 'rj:RJ12345$i',
          track: MusicTrack(
            path: track.path,
            displayName: track.displayName,
            groupKey: track.groupKey,
            groupTitle: track.groupTitle,
            groupSubtitle: subtitle,
            isSingle: false,
          ),
          milliseconds: 50,
          lastPlayedAtMs: 100 + i,
        ),
        legacyOrder: i,
      );
    }
    final bytes = await a.exportSyncBytes();
    final history = CrossPlatformSyncService.decodeSyncBytes(bytes).history;
    expect(history, hasLength(subtitles.length));
    expect(history.where((row) => row.subtitle.isNotEmpty).single.subtitle, 'Circle');
    final result = await b.importSyncBytes(bytes);
    expect(result.historyChanged, isTrue);
    expect(result.hasChanges, isTrue);
    expect((await b.importSyncBytes(bytes)).hasChanges, isFalse);
  });

  test('history deletion, undo, and replay converge across devices', () async {
    final source = await makeDatabase('history-source');
    final destination = await makeDatabase('history-destination');
    final sourceSync = syncService(source);
    final destinationSync = syncService(destination);
    const workKey = 'rj:RJ123456';
    final initial = ListeningWorkRecord(
      workKey: workKey,
      track: track,
      milliseconds: 1000,
      lastPlayedAtMs: 100000,
    );
    Future<void> played(String id, ListeningWorkRecord work) async {
      await source.importListeningBatch(id, [
        ListeningDayRecord(date: '2026-11-26', totalMs: work.milliseconds, works: [work]),
      ]);
    }

    await played('first', initial);
    final old = await sourceSync.exportSyncBytes();
    await destinationSync.importSyncBytes(old);
    await destination.removeListeningHistoryEntry(workKey);
    final deleted = await destinationSync.exportSyncBytes();
    await destinationSync.importSyncBytes(old);
    await sourceSync.importSyncBytes(deleted);
    expect(await destination.countListeningHistory(), 0);
    expect(await source.countListeningHistory(), 0);

    await destination.restoreListeningHistoryEntry(initial, legacyOrder: 0);
    await sourceSync.importSyncBytes(await destinationSync.exportSyncBytes());
    expect(await source.countListeningHistory(), 1);
    expect((await source.findListeningTrack(workKey))?['last_played_at_ms'], 100000);
    await sourceSync.importSyncBytes(deleted);
    expect(await source.countListeningHistory(), 1);

    await destination.removeListeningHistoryEntry(workKey);
    final deletedAgain = await destinationSync.exportSyncBytes();
    await sourceSync.importSyncBytes(deletedAgain);
    await played('late-old-native-batch', initial);
    expect(await source.countListeningHistory(), 0);
    await played(
      'replay',
      ListeningWorkRecord(
        workKey: workKey,
        track: track,
        milliseconds: 1000,
        lastPlayedAtMs: DateTime.now().add(const Duration(seconds: 1)).millisecondsSinceEpoch,
      ),
    );
    await destinationSync.importSyncBytes(await sourceSync.exportSyncBytes());
    expect(await destination.countListeningHistory(), 1);
  });

  test(
    'a recent play does not override the independent favorite clock',
    () async {
      final source = await makeDatabase('favorite-source');
      final destination = await makeDatabase('favorite-destination');
      final sourceSync = syncService(source);
      final destinationSync = syncService(destination);
      final favored = track.copyWith(
        isFavorite: true,
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(100000),
      );
      await source.saveAllTracks([favored]);
      await destination.saveAllTracks([track]);
      final original = await sourceSync.exportSyncBytes();
      await destinationSync.importSyncBytes(original);
      expect((await destination.loadTrackDetail(track.path))?.isFavorite, isTrue);

      await destination.saveAllTracks([favored.copyWith(isFavorite: false)]);
      await source.updateTrackPlaybackHistory([
        favored.copyWith(
          lastPlayedAt: DateTime.now().add(const Duration(minutes: 1)),
          lastPlayedPosition: const Duration(seconds: 60),
        ),
      ]);
      final unfavorited = await destinationSync.exportSyncBytes();
      await sourceSync.importSyncBytes(unfavorited);
      await destinationSync.importSyncBytes(original);
      expect((await source.loadTrackDetail(track.path))?.isFavorite, isFalse);
      expect(
        (await source.loadTrackDetail(track.path))?.lastPlayedPosition,
        const Duration(seconds: 60),
      );
      expect((await destination.loadTrackDetail(track.path))?.isFavorite, isFalse);
    },
  );

  test(
    'older backups identify their installation by the first native usage batch',
    () async {
      Future<({String device, int total})> exportLegacy(
        String label,
        String firstBatch,
        int additionalMs,
      ) async {
        final file = '${tempDir.path}/$label.db';
        final raw = await SqliteDatabase.open(file);
        await AppDatabase.createSchemaForTest(raw);
        final database = AppDatabase.test(raw);
        await database.importListeningBatch(firstBatch, [
          const ListeningDayRecord(date: '2026-11-26', totalMs: 30000, works: []),
        ]);
        if (additionalMs > 0) {
          await database.importListeningBatch('windows:later:1', [
            ListeningDayRecord(date: '2026-11-26', totalMs: additionalMs, works: []),
          ]);
        }
        await raw.close();
        final portable = await database.extractPortableBackupData(
          candidatePath: file,
          fallbackDeviceId: 'legacy-backup:windows',
          interestSettingKeys: const [],
        );
        final snapshot = portable.syncSnapshot;
        return (
          device: snapshot.deviceId,
          total: snapshot.deviceDayLedger[snapshot.deviceId]!['2026-11-26']!,
        );
      }

      final older = await exportLegacy('legacy-old', 'windows:device-a:1', 0);
      final newer = await exportLegacy('legacy-new', 'windows:device-a:1', 15000);
      final unrelated = await exportLegacy('legacy-independent', 'windows:device-b:1', 0);
      expect(older.device, newer.device);
      expect(older.device, isNot(unrelated.device));
      final receiver = await makeDatabase('legacy-receiver');
      final sync = syncService(receiver);
      for (final data in [older, newer, older]) {
        await sync.applySyncBundle(
          CrossPlatformSyncBundle(
            formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
            deviceId: data.device,
            deviceName: 'Windows',
            platform: 'windows',
            exportedAt: DateTime.now(),
            tracks: [],
            deviceDayLedger: {
              data.device: {'2026-11-26': data.total},
            },
            deviceWorkDayLedger: {},
            history: [],
            timeSegments: [],
            deletedTimeSegments: {},
            interests: {},
          ),
        );
      }
      expect(_daysMap(await receiver.loadListeningDays())['2026-11-26'], 45000);
    },
  );

  test(
    'independent legacy backups without import batches sum listening time and remain idempotent',
    () async {
      Future<({String device, int total})> exportLegacyWithoutBatch(
        String label, {
        required String fingerprint,
        required int totalMs,
      }) async {
        final file = '${tempDir.path}/$label.db';
        final raw = await SqliteDatabase.open(file);
        await AppDatabase.createSchemaForTest(raw);
        // Even identical session/track paths on independent installs must NOT
        // conflate their legacy listening ledgers.
        await raw.insert('sessions', <String, Object?>{
          'id': 'shared-default-session',
          'track_path': '/shared/track.mp3',
          'is_temporary': 0,
          'loop_mode': 0,
          'created_at_ms': 1700000000000,
        });
        await raw.insert('listening_days', <String, Object?>{
          'date': '2026-11-26',
          'milliseconds': totalMs,
        });
        await raw.close();
        final helper = await makeDatabase('helper-$label');
        final portable = await helper.extractPortableBackupData(
          candidatePath: file,
          fallbackDeviceId: 'legacy-backup:windows',
          interestSettingKeys: const [],
          legacySourceFingerprint: fingerprint,
        );
        final snapshot = portable.syncSnapshot;
        return (
          device: snapshot.deviceId,
          total: snapshot.deviceDayLedger[snapshot.deviceId]!['2026-11-26']!,
        );
      }

      final installA = await exportLegacyWithoutBatch(
        'install-a',
        fingerprint: 'sha256-archive-a',
        totalMs: 30000,
      );
      final installARepeat = await exportLegacyWithoutBatch(
        'install-a-repeat',
        fingerprint: 'sha256-archive-a',
        totalMs: 30000,
      );
      final installB = await exportLegacyWithoutBatch(
        'install-b',
        fingerprint: 'sha256-archive-b',
        totalMs: 25000,
      );

      expect(installA.device, installARepeat.device);
      expect(installA.device, isNot(installB.device));

      final receiver = await makeDatabase('legacy-nobatch-receiver');
      final sync = syncService(receiver);
      for (final data in [installA, installB, installARepeat, installB]) {
        await sync.applySyncBundle(
          CrossPlatformSyncBundle(
            formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
            deviceId: data.device,
            deviceName: 'Windows',
            platform: 'windows',
            exportedAt: DateTime.now(),
            tracks: [],
            deviceDayLedger: {
              data.device: {'2026-11-26': data.total},
            },
            deviceWorkDayLedger: {},
            history: [],
            timeSegments: [],
            deletedTimeSegments: {},
            interests: {},
          ),
        );
      }
      // Install A (30000) + Install B (25000) = 55000 (not max=30000, idempotent on repeat).
      expect(_daysMap(await receiver.loadListeningDays())['2026-11-26'], 55000);
    },
  );

  test(
    'CrossPlatformMediaIdentity matches Windows filesystem paths and Android SAF content URIs',
    () {
      final windowsTrack = MusicTrack(
        path: r'E:\ASMR\[Circle] RJ123456 Title\SEなし\01_耳かき.wav',
        displayName: '01_耳かき.wav',
        groupKey: r'E:\ASMR\[Circle] RJ123456 Title',
        groupTitle: '[Circle] RJ123456 Title',
        groupSubtitle: r'E:\ASMR\[Circle] RJ123456 Title',
        isSingle: false,
      );
      final androidSafTrack = MusicTrack(
        path:
            'content://com.android.externalstorage.documents/tree/primary%3AASMR/document/'
            'primary%3AASMR%2FRJ123456%2FSE%E3%81%AA%E3%81%97%2F01_%E8%80%B3%E3%81%8B%E3%81%8D.mp3',
        displayName: '01_耳かき.mp3',
        groupKey:
            'content://com.android.externalstorage.documents/tree/primary%3AASMR/document/'
            'primary%3AASMR%2FRJ123456',
        groupTitle: 'RJ123456',
        groupSubtitle: 'primary:ASMR/RJ123456',
        isSingle: false,
      );

      final winId = CrossPlatformMediaIdentity.fromTrack(windowsTrack)!;
      final safId = CrossPlatformMediaIdentity.fromTrack(androidSafTrack)!;

      expect(winId.workKey, 'rj:RJ123456');
      expect(safId.workKey, 'rj:RJ123456');
      expect(winId.relativePath, 'SEなし/01_耳かき.wav');
      expect(safId.relativePath, 'SEなし/01_耳かき.mp3');
      // Stem sync keys match across container conversions (.wav <-> .mp3)!
      expect(winId.stemSyncKey, safId.stemSyncKey);
      expect(winId.stemSyncKey, 'rj:RJ123456::seなし/01_耳かき');
    },
  );

  test(
    'schema v20/v21 upgrades cleanly to v22 and pre-v22 backup DB remains valid',
    () async {
      final legacyDbPath = '${tempDir.path}/legacy_v20.db';
      final rawDb = await SqliteDatabase.open(legacyDbPath);
      await AppDatabase.createSchemaForTest(rawDb);
      for (final table in <String>[
        'sync_track_states',
        'sync_work_states',
        'sync_listening_day_ledger',
        'sync_listening_work_ledger',
        'sync_deleted_time_segments',
      ]) {
        await rawDb.execute('DROP TABLE IF EXISTS $table');
      }
      await rawDb.execute('PRAGMA user_version = 20');
      await rawDb.close();

      // Backup validator must still accept pre-v22 .dabackup SQLite files without sync_* tables,
      // and migrate them cleanly to v22.
      final inspectorDb = await SqliteDatabase.open(
        '${tempDir.path}/inspector.db',
      );
      await AppDatabase.createSchemaForTest(inspectorDb);
      final inspector = AppDatabase.test(inspectorDb);
      addTearDown(inspectorDb.close);
      final sourceVersion = await inspector.validateAndMigrateRestoreCandidate(legacyDbPath);
      expect(sourceVersion, 20);

      // Verify upgraded DB now has all sync_* tables.
      final upgradedRaw = await SqliteDatabase.open(legacyDbPath);
      addTearDown(upgradedRaw.close);
      final tables = (await upgradedRaw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      )).map((r) => r['name'] as String).toSet();
      expect(
        tables,
        containsAll(<String>[
          'sync_track_states',
          'sync_work_states',
          'sync_listening_day_ledger',
          'sync_listening_work_ledger',
          'sync_deleted_time_segments',
        ]),
      );
    },
  );

  test(
    'merges progress, favorites, G-Counter listening duration idempotently, timeline tombstones, and interests',
    () async {
      final (winDb, andDb) = await openPair('windows.db', 'android.db');

      final winLibRepo = SqliteLibraryRepository(database: winDb);
      final andLibRepo = SqliteLibraryRepository(database: andDb);

      // Windows holds WAV files; Android holds MP3 files in SAF URI tree for the same RJ123456 work.
      final winTrack = MusicTrack(
        path: r'D:\Voice\[Circle] RJ123456 Sleep\SEなし\01.wav',
        displayName: '01.wav',
        groupKey: r'D:\Voice\[Circle] RJ123456 Sleep',
        groupTitle: '[Circle] RJ123456 Sleep',
        groupSubtitle: r'D:\Voice\[Circle] RJ123456 Sleep',
        isSingle: false,
        duration: const Duration(minutes: 40),
        isFavorite: true,
        lastPlayedPosition: const Duration(minutes: 5),
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(1000000),
      );
      const safGroup =
          'content://com.android.externalstorage.documents/tree/primary%3AVoice/document/primary%3AVoice%2FRJ123456';
      const safTrackPath = '$safGroup%2FSE%E3%81%AA%E3%81%97%2F01.mp3';
      final andTrack = MusicTrack(
        path: safTrackPath,
        displayName: '01.mp3',
        groupKey: safGroup,
        groupTitle: 'RJ123456',
        groupSubtitle: 'primary:Voice/RJ123456',
        isSingle: false,
        duration: const Duration(minutes: 40),
        lastPlayedPosition: const Duration(minutes: 18),
        lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(2000000),
      );

      await winLibRepo.saveAllTracks(<MusicTrack>[winTrack]);
      await andLibRepo.saveAllTracks(<MusicTrack>[andTrack]);

      // Listening durations: Windows = 30 min on 2026-11-24; Android = 45 min on 2026-11-24.
      await winDb.importListeningBatch('win-b1', <ListeningDayRecord>[
        ListeningDayRecord(
          date: '2026-11-24',
          totalMs: 1800000,
          works: <ListeningWorkRecord>[
            ListeningWorkRecord(
              workKey: 'rj:RJ123456',
              track: winTrack,
              milliseconds: 1800000,
              lastPlayedAtMs: 1000000,
            ),
          ],
        ),
      ]);
      await andDb.importListeningBatch('and-b1', <ListeningDayRecord>[
        ListeningDayRecord(
          date: '2026-11-24',
          totalMs: 2700000,
          works: <ListeningWorkRecord>[
            ListeningWorkRecord(
              workKey: 'rj:RJ123456',
              track: andTrack,
              milliseconds: 2700000,
              lastPlayedAtMs: 2000000,
            ),
          ],
        ),
      ]);

      // Windows saves two timeline labels on 01.wav.
      final winSegKey = TimeSegmentLabel.trackKeyFor(winTrack);
      await winDb.upsertTimeSegmentLabel(
        TimeSegmentLabelRecord(
          id: 'seg-keep',
          trackKey: winSegKey,
          name: 'Whispering',
          startMs: 10000,
          endMs: 60000,
          colorValue: 0xFF42A5F5,
          createdAtMs: 1500000,
          updatedAtMs: 1500000,
        ),
      );
      await winDb.upsertTimeSegmentLabel(
        TimeSegmentLabelRecord(
          id: 'seg-delete',
          trackKey: winSegKey,
          name: 'Old Marker',
          startMs: 70000,
          endMs: 90000,
          colorValue: 0xFFEF5350,
          createdAtMs: 1500000,
          updatedAtMs: 1500000,
        ),
      );

      // Interest preferences: Windows likes 耳かき & learned 3.0 weight; Android excludes ホラー & learned 2.0 weight.
      final tagPrefKey = AsmrPreferencesStore.interestCatalogKeys.keys.first;
      final tagCatKey = AsmrPreferencesStore.interestCatalogKeys[tagPrefKey]!;
      final winInitialTags = AsmrTagPreferences();
      final earKey = winInitialTags.resolve('耳かき');
      final whisperKey = winInitialTags.resolve('ささやき');
      winInitialTags.manualInterests.add(earKey);
      winInitialTags.selectionUpdatedAt[earKey] = 1000;
      winInitialTags.learned[whisperKey] = 3.0;
      await winDb.saveAppSetting(tagPrefKey, jsonEncode(winInitialTags.toPreferenceJson()));
      await winDb.saveAppSetting(tagCatKey, jsonEncode(winInitialTags.toCatalogJson()));

      final andInitialTags = AsmrTagPreferences();
      final horrorKey = andInitialTags.resolve('ホラー');
      final andWhisperKey = andInitialTags.resolve('ささやき');
      andInitialTags.excluded.add(horrorKey);
      andInitialTags.selectionUpdatedAt[horrorKey] = 2000;
      andInitialTags.learned[andWhisperKey] = 2.0;
      await andDb.saveAppSetting(tagPrefKey, jsonEncode(andInitialTags.toPreferenceJson()));
      await andDb.saveAppSetting(tagCatKey, jsonEncode(andInitialTags.toCatalogJson()));

      final winUpdatedPaths = <String>{};
      final andUpdatedPaths = <String>{};
      final winService = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: winDb),
        platformName: 'windows',
        deviceName: 'Desktop-PC',
        onSyncApplied: (paths, _, {updatedDetailTargets = const {}}) async =>
            winUpdatedPaths.addAll(paths),
      );
      final andService = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: andDb),
        platformName: 'android',
        deviceName: 'Pixel-Bedside',
        onSyncApplied: (paths, _, {updatedDetailTargets = const {}}) async =>
            andUpdatedPaths.addAll(paths),
      );
      addTearDown(() {
        winService.dispose();
        andService.dispose();
      });

      // Step 1: Export unified .dabackup from Windows -> mergeBackup on Android,
      // then export .dabackup from Android -> mergeBackup on Windows.
      final winSupportDir = Directory('${tempDir.path}/win_support');
      final andSupportDir = Directory('${tempDir.path}/and_support');
      final winBackupService = DataBackupService(
        database: winDb,
        accountStore: _MemoryAsmrTokenStore(),
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => winSupportDir,
        platformName: 'windows',
      );
      final andBackupService = DataBackupService(
        database: andDb,
        accountStore: _MemoryAsmrTokenStore(),
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => andSupportDir,
        platformName: 'android',
      );

      await SqliteCollectionStore(winDb).write(const [
        CollectionRow(
          kind: 'group',
          id: 'g',
          data: {'name': 'Sleep', 'created': '1'},
        ),
        CollectionRow(
          kind: 'item',
          id: 'g:local:1',
          data: {
            'source': 'local',
            'work': 'local:1',
            'group': 'g',
            'title': 'Local',
            'created': '2',
            'code': 'RJ123456',
          },
        ),
        CollectionRow(
          kind: 'binding',
          id: 'local:1',
          data: {'path': 'D:/private'},
        ),
      ], []);
      final winBackupFile = await winBackupService.exportBackup(
        '${tempDir.path}/win.dabackup',
      );
      final andInspection = await andBackupService.prepareBackup(winBackupFile.path);
      addTearDown(andInspection.dispose);
      expect(andInspection.isSamePlatform, isFalse);
      expect(andInspection.manifest.platform, 'windows');
      await andBackupService.mergeBackup(
        winBackupFile.path,
        syncService: andService,
        inspection: andInspection,
      );

      final portableRows = await SqliteCollectionStore(andDb).read();
      expect(portableRows.map((r) => r.kind), unorderedEquals(['group', 'item']));
      expect(portableRows.singleWhere((r) => r.kind == 'item').data['code'], 'RJ123456');

      final andBackupFile = await andBackupService.exportBackup(
        '${tempDir.path}/and.dabackup',
      );
      await winBackupService.mergeBackup(andBackupFile.path, syncService: winService);

      // Verify LWW progress: Android's newer 18m position wins on Windows; Windows' favorite=true wins on Android!
      final winLoadedTrack = (await winLibRepo.loadTrackDetails(<String>{
        winTrack.path,
      }))[winTrack.path]!;
      final andLoadedTrack = (await andLibRepo.loadTrackDetails(<String>{
        andTrack.path,
      }))[andTrack.path]!;
      expect(winUpdatedPaths, contains(winTrack.path));
      expect(andUpdatedPaths, contains(andTrack.path));
      expect(winLoadedTrack.lastPlayedPosition, const Duration(minutes: 18));
      expect(andLoadedTrack.isFavorite, isTrue);

      // Verify G-Counter additive listening duration (30m + 45m = 75m = 4,500,000 ms) on BOTH devices!
      expect(_daysMap(await winDb.loadListeningDays())['2026-11-24'], 4500000);
      expect(_daysMap(await andDb.loadListeningDays())['2026-11-24'], 4500000);

      // Repeat bidirectional sync twice more with NO new playback -> zero double-counting!
      for (var i = 0; i < 2; i++) {
        final wBytes = await winService.exportSyncBytes();
        await andService.importSyncBytes(wBytes);
        final aBytes = await andService.exportSyncBytes();
        await winService.importSyncBytes(aBytes);
      }
      expect(_daysMap(await winDb.loadListeningDays())['2026-11-24'], 4500000);
      expect(_daysMap(await andDb.loadListeningDays())['2026-11-24'], 4500000);

      // Verify timeline segments can be loaded on Android (even with .mp3 stem!) and tombstone deletion propagates!
      final andSegKey = TimeSegmentLabel.trackKeyFor(andTrack);
      final andSegmentsBeforeDelete = await andDb.loadTimeSegmentLabels(andSegKey);
      expect(
        andSegmentsBeforeDelete.map((s) => s.id),
        containsAll(<String>['seg-keep', 'seg-delete']),
      );

      await andDb.deleteTimeSegmentLabel('seg-delete');
      final afterDeleteBytes = await andService.exportSyncBytes();
      await winService.importSyncBytes(afterDeleteBytes);

      final winSegmentsAfterDelete = await winDb.loadTimeSegmentLabels(winSegKey);
      expect(winSegmentsAfterDelete.map((s) => s.id), <String>['seg-keep']);

      // Verify merged ASMR tag interests (both manual states + summed 3+2=5 learned weights without inflation).
      final mergedWinTags = AsmrTagPreferences.fromJson(
        jsonDecode((await winDb.loadAppSetting(tagPrefKey))!)
            as Map<String, dynamic>,
        catalog:
            jsonDecode((await winDb.loadAppSetting(tagCatKey))!)
                as Map<String, dynamic>,
      );
      expect(mergedWinTags.manualInterests, contains(earKey));
      expect(mergedWinTags.excluded, contains(horrorKey));
      expect(mergedWinTags.learned[whisperKey], 5.0);

      // Verify corrupted .dasync bytes are rejected by SHA-256 verification.
      final validBytes = await winService.exportSyncBytes();
      final unzipped = Map<String, Object?>.from(
        jsonDecode(utf8.decode(gzip.decode(validBytes))) as Map,
      );
      unzipped['sha256'] = '0' * 64;
      final tamperedBytes = Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(unzipped))));
      expect(
        () => CrossPlatformSyncService.decodeSyncBytes(tamperedBytes),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'a valid 73 MiB sync payload round-trips through its Base64 envelope',
    () {
      const reviewLength = 73 * 1024 * 1024;
      final bundle = CrossPlatformSyncBundle(
        formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
        deviceId: 'device',
        deviceName: 'test',
        platform: 'windows',
        exportedAt: DateTime.utc(2026),
        tracks: const [],
        deviceDayLedger: const {},
        deviceWorkDayLedger: const {},
        history: const [],
        timeSegments: const [],
        deletedTimeSegments: const {},
        interests: const {},
        workStates: [
          SyncWorkStateEntry(
            workKey: 'rj:RJ123456',
            rjCode: 'RJ123456',
            reviewText: 'a' * reviewLength,
          ),
        ],
      );

      final compressed = CrossPlatformSyncService.encodeSyncBundle(bundle);
      final restored = CrossPlatformSyncService.decodeSyncBytes(compressed);
      expect(restored.workStates.single.reviewText.length, reviewLength);
    },
    skip: !const bool.fromEnvironment('LARGE_SYNC_PAYLOAD_TEST'),
  );

  test('WebDAV publishes to separate accounts at the same URL', () async {
    final database = await makeDatabase('account-sync');
    final baseUri = Uri.parse('https://dav.example.test/audio/');
    final alice = _RecordingWebDavUploads(baseUri);
    final bob = _RecordingWebDavUploads(baseUri);
    final service = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: database),
      webDavClientFactory: ({required baseUri, username, password}) =>
          username == 'alice' ? alice : bob,
    );
    addTearDown(service.dispose);
    await service.setWebDavSyncEnabled(true);

    final results = await service.syncNow(
      webDav: true,
      resolveSources: () => [
        (
          id: 'first',
          baseUri: baseUri,
          username: 'alice',
          password: 'one',
          allowInsecureTls: false,
        ),
        (
          id: 'second',
          baseUri: baseUri,
          username: 'bob',
          password: 'two',
          allowInsecureTls: false,
        ),
      ],
    );

    expect(results.single, same(service.lastWebDav));
    expect(results.single.failedSources, isEmpty);
    expect(service.webDavSettings.lastSyncedAtMs, isNotNull);
    expect(service.lastLan, isNull);
    final aliceFile = alice.uploads.entries.single;
    final bobFile = bob.uploads.entries.single;
    expect(bobFile.key, aliceFile.key);
    expect(bobFile.value, orderedEquals(aliceFile.value));
  });

  test(
    'WebDAV skips unchanged uploads and republishes missing files',
    () async {
      final database = await makeDatabase('unchanged-upload');
      final baseUri = Uri.parse('https://dav.example.test/audio/');
      final client = _RecordingWebDavUploads(baseUri);
      var now = DateTime.utc(2026, 11, 25);
      CrossPlatformSyncService makeService() {
        final service = CrossPlatformSyncService(
          repository: SqliteCrossPlatformSyncRepository(database: database),
          webDavClientFactory: ({required baseUri, username, password}) => client,
          clock: () => now,
        );
        addTearDown(service.dispose);
        return service;
      }

      List<WebDavSyncSource> sources() => [
        (
          id: 'dav',
          baseUri: baseUri,
          username: 'reader',
          password: null,
          allowInsecureTls: false,
        ),
      ];
      final service = makeService();
      await service.setWebDavSyncEnabled(true);
      await service.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 1);

      now = now.add(const Duration(minutes: 10));
      await service.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 1);
      final restarted = makeService();
      await restarted.initialize();
      await restarted.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 1);

      client.uploads.clear();
      await restarted.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 2);

      await database.importListeningBatch('changed', [
        const ListeningDayRecord(date: '2026-11-25', totalMs: 1500, works: []),
      ]);
      await restarted.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 3);
      final own = client.uploads.keys.single;
      client.uploads[own] = Uint8List(client.uploads[own]!.length);
      await restarted.syncWithWebDav(resolveSources: sources);
      expect(client.uploadCount, 4);
    },
  );

  test(
    'WebDAV keeps merging and publishing when individual peers fail',
    () async {
      final peerDatabase = await makeDatabase('valid-peer');
      final localDatabase = await makeDatabase('partial-peer-sync');
      await peerDatabase.importListeningBatch('batch', [
        const ListeningDayRecord(date: '2026-11-25', totalMs: 1500, works: []),
      ]);
      final baseUri = Uri.parse('https://dav.example.test/audio/');
      final client = _RecordingWebDavUploads(
        baseUri,
        peerBytes: await syncService(peerDatabase).exportSyncBytes(),
        failedPeers: {'removed.dasync': null, 'invalid.dasync': Uint8List(3)},
      );
      final service = syncService(localDatabase, client);
      await service.setWebDavSyncEnabled(true);
      Future<CrossPlatformSyncSummary?> sync() => service.syncWithWebDav(
        resolveSources: () => [
          (
            id: 'dav',
            baseUri: baseUri,
            username: 'reader',
            password: null,
            allowInsecureTls: false,
          ),
        ],
      );

      final partial = await sync();
      expect(partial?.peersMerged, 1);
      expect(partial?.failures, 2);
      expect(service.lastWebDav?.failedSources, {'dav'});
      expect(service.lastWebDav?.summaries.single, same(partial));
      expect(service.lastLan, isNull);
      expect(service.webDavSettings.lastSyncedAtMs, isNull);
      expect(_daysMap(await localDatabase.loadListeningDays())['2026-11-25'], 1500);
      expect(client.uploads, hasLength(1));

      expect((await sync())?.peersMerged, 0);
      expect(client.downloads, 1);
      expect(client.failedPeerDownloads, 4);
      expect(client.uploads, hasLength(1));
      expect(client.uploadCount, 1);
    },
  );

  test(
    'WebDAV reads the peer again after a source URL or account changes',
    () async {
      final sourceDatabase = await makeDatabase('peer-marker-source');
      final localDatabase = await makeDatabase('peer-marker-local');
      final peer = syncService(sourceDatabase);
      final original = Uri.parse('https://dav.example.test/audio/');
      final moved = Uri.parse('https://dav.example.test/other/');
      final accounts = <(Uri, String), _RecordingWebDavUploads>{};
      final local = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: localDatabase),
        webDavClientFactory: ({required baseUri, username, password}) =>
            accounts[(baseUri, username)]!,
      );
      addTearDown(local.dispose);
      await local.setWebDavSyncEnabled(true);

      for (final (index, (url, username)) in [
        (original, 'alice'),
        (moved, 'alice'),
        (moved, 'bob'),
      ].indexed) {
        final date = '2026-11-${24 + index}';
        await sourceDatabase.importListeningBatch('batch-$index', [
          ListeningDayRecord(date: date, totalMs: 1000, works: const []),
        ]);
        final client = _RecordingWebDavUploads(url, peerBytes: await peer.exportSyncBytes());
        accounts[(url, username)] = client;
        final source = (
          id: 'same-id',
          baseUri: url,
          username: username,
          password: null,
          allowInsecureTls: false,
        );

        final merged = await local.syncWithWebDav(resolveSources: () => [source]);
        expect(merged?.peersMerged, 1);
        expect(_daysMap(await localDatabase.loadListeningDays())[date], 1000);
        expect(client.downloads, 1);

        final unchanged = await local.syncWithWebDav(resolveSources: () => [source]);
        expect(unchanged?.peersMerged, 0);
        expect(client.downloads, 1);
      }
    },
  );

  test(
    'WebDAV merges peer shards across sources and skips unchanged ETags per source',
    () async {
      final shards = <String, Uint8List>{};
      final directories = {'/sync/', '/sync/.dasync/', '/other/'};
      var peerDownloads = 0;
      String? failedMethod;
      late String firstDeviceFile;

      final webDavServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => webDavServer.close(force: true));
      webDavServer.listen((req) async {
        final path = Uri.decodeFull(req.uri.path);
        if (path.startsWith('/sync/') && req.method == failedMethod) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          return;
        }
        switch (req.method) {
          case 'MKCOL':
            final parent = req.uri.resolve('..').path;
            if (directories.contains(parent)) {
              directories.add(path);
              req.response.statusCode = HttpStatus.created;
            } else {
              req.response.statusCode = HttpStatus.conflict;
            }
            await req.response.close();
          case 'PUT':
            final b = BytesBuilder();
            await for (final c in req) {
              b.add(c);
            }
            shards[path] = b.takeBytes();
            req.response.statusCode = HttpStatus.created;
            await req.response.close();
          case 'MOVE':
            final dest = Uri.decodeFull(Uri.parse(req.headers.value('Destination')!).path);
            shards[dest] = shards.remove(path)!;
            req.response.statusCode = HttpStatus.noContent;
            await req.response.close();
          case 'GET':
            if (path.endsWith('/$firstDeviceFile')) peerDownloads++;
            req.response.statusCode = HttpStatus.ok;
            req.response.add(shards[path]!);
            await req.response.close();
          case 'PROPFIND':
            if (!directories.contains(path)) {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
              return;
            }
            final buf = StringBuffer('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">');
            buf.write(
              '<d:response><d:href>${req.uri.path}</d:href>'
              '<d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>'
              '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
            );
            for (final entry in shards.entries) {
              if (entry.key.startsWith(path) && entry.key.endsWith('.dasync')) {
                buf.write(
                  '<d:response><d:href>${entry.key}</d:href>'
                  '<d:propstat><d:prop><d:resourcetype/>'
                  '<d:getcontentlength>${entry.value.length}</d:getcontentlength>'
                  '<d:getetag>"v1"</d:getetag></d:prop>'
                  '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
                );
              }
            }
            buf.write('</d:multistatus>');
            req.response.statusCode = HttpStatus.multiStatus;
            req.response.write(buf.toString());
            await req.response.close();
        }
      });

      final rawA = await SqliteDatabase.open(
        '${tempDir.path}/devA.db',
      );
      final rawB = await SqliteDatabase.open(
        '${tempDir.path}/devB.db',
      );
      addTearDown(() async {
        await rawA.close();
        await rawB.close();
      });
      await AppDatabase.createSchemaForTest(rawA);
      await AppDatabase.createSchemaForTest(rawB);
      final dbA = AppDatabase.test(rawA);
      final dbB = AppDatabase.test(rawB);

      await dbA.importListeningBatch('a1', const <ListeningDayRecord>[
        ListeningDayRecord(date: '2026-11-24', totalMs: 600000, works: []),
      ]);

      CrossPlatformSyncService buildService(AppDatabase db) =>
          CrossPlatformSyncService(
            repository: SqliteCrossPlatformSyncRepository(database: db),
            readSecret: (_) async => 'p',
            webDavClientFactory: ({required baseUri, username, password}) =>
                WebDavClient(baseUri: baseUri, username: username, password: password),
          );

      final serviceA = buildService(dbA);
      final serviceB = buildService(dbB);
      addTearDown(() {
        serviceA.dispose();
        serviceB.dispose();
      });

      final serverUrl = 'http://127.0.0.1:${webDavServer.port}';
      final syncUrl = '$serverUrl/sync/.dasync/';
      const configKey = 'cross_platform_webdav_sync_v1';
      final legacySettings = jsonEncode(
        WebDavSyncSettings(
          url: syncUrl,
          username: 'u',
          passwordConfigured: true,
          autoSyncEnabled: true,
        ).toJson(),
      );
      await AppPreferences.setString(configKey, legacySettings);
      await serviceA.syncWithWebDav();
      firstDeviceFile = shards.keys.single.split('/').last;

      // Clear peer marker prefs to simulate Device B's own SharedPreferences store.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await AppPreferences.init();
      await AppPreferences.setString(configKey, legacySettings);

      final firstPull = await serviceB.syncWithWebDav();
      expect(firstPull?.peersMerged, 1);
      expect(_daysMap(await dbB.loadListeningDays())['2026-11-24'], 600000);
      expect(peerDownloads, 1);

      // Second WebDAV sync sees identical ETag for Device A's shard -> skips GET download!
      final secondPull = await serviceB.syncWithWebDav();
      expect(secondPull?.peersMerged, 0);
      expect(peerDownloads, 1);

      await serviceB.setWebDavSyncEnabled(false);
      expect(await serviceB.syncWithWebDav(), isNull);
      expect(serviceB.webDavSettings.url, syncUrl);
      expect(serviceB.webDavSettings.passwordConfigured, isTrue);
      await AppPreferences.setString(
        configKey,
        jsonEncode({
          ...serviceB.webDavSettings.toJson(),
          'sourceId': 'previous-binding',
          'autoSyncEnabled': true,
        }),
      );
      final restarted = buildService(dbB);
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.webDavSettings.autoSyncEnabled, isTrue);
      expect(await restarted.syncWithWebDav(), isNull);

      final first = (
        id: 'first',
        baseUri: Uri.parse('$serverUrl/sync/'),
        username: 'u',
        password: 'p',
        allowInsecureTls: false,
      );
      final second = (
        id: 'second',
        baseUri: Uri.parse('$serverUrl/other/'),
        username: 'u',
        password: 'p',
        allowInsecureTls: false,
      );
      final initialMediaSync = await restarted.syncWithWebDav(
        resolveSources: () => [first, second],
      );
      expect(initialMediaSync?.peersMerged, 1);
      expect(peerDownloads, 2);
      expect(directories, contains('/other/.dasync/devices/'));

      await dbA.importListeningBatch('a2', const <ListeningDayRecord>[
        ListeningDayRecord(date: '2026-11-25', totalMs: 300000, works: []),
      ]);
      shards['/other/.dasync/devices/$firstDeviceFile'] = await serviceA.exportSyncBytes();

      // Two sources may expose the same device file name and ETag independently.
      final both = await restarted.syncWithWebDav(resolveSources: () => [first, second]);
      expect(both?.peersMerged, 1);
      expect(peerDownloads, 3);
      expect(_daysMap(await dbB.loadListeningDays())['2026-11-25'], 300000);
      final localPath = shards.keys.singleWhere(
        (path) => path.startsWith('/sync/') && !path.endsWith('/$firstDeviceFile'),
      );
      final secondLocalPath = localPath.replaceFirst('/sync/', '/other/');
      expect(shards[secondLocalPath], orderedEquals(shards[localPath]!));
      final exported = CrossPlatformSyncService.decodeSyncBytes(shards[localPath]!);
      final firstDeviceId = firstDeviceFile.split('.').first;
      expect(exported.deviceDayLedger[firstDeviceId]?['2026-11-25'], 300000);

      final unchanged = await restarted.syncWithWebDav(resolveSources: () => [first, second]);
      expect(unchanged?.peersMerged, 0);
      expect(peerDownloads, 3);

      for (final method in ['PROPFIND', 'PUT']) {
        failedMethod = method;
        shards.remove(secondLocalPath);
        expect(await restarted.syncWithWebDav(resolveSources: () => [first, second]), isNotNull);
        expect(shards, contains(secondLocalPath));
      }
    },
  );

  test(
    'merges work-level reviews, listenStatus (including status clear), and metadata across platforms via .dasync v23',
    () async {
      final (winDb, andDb) = await openPair('win_work_sync.db', 'and_work_sync.db');
      final winLibRepo = SqliteLibraryRepository(database: winDb);

      const winFolder = r'E:\Voice\[Circle] RJ246810 Cozy Rain';
      final winTarget = AudioDetailTarget.libraryRootFolder(winFolder);
      await winLibRepo.upsert(
        AudioDetail(
          target: winTarget,
          rjCode: 'RJ246810',
          workTitle: 'Old Title',
          circleName: 'OldCircle',
          voiceActors: const <String>['CV-1'],
          tags: const <String>['雨音'],
          listenStatus: WorkListenStatus.marked,
          userRating: 3,
          reviewText: 'Initial note',
          reviewUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
      );

      final updatedTargets = <(String, String)>{};
      final winService = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: winDb),
        platformName: 'windows',
        deviceName: 'PC',
        onSyncApplied: (_, _, {updatedDetailTargets = const {}}) async =>
            updatedTargets.addAll(updatedDetailTargets),
      );
      final andService = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: andDb),
        platformName: 'android',
        deviceName: 'Phone',
      );
      addTearDown(() {
        winService.dispose();
        andService.dispose();
      });

      // Phone edits remote work metadata + review and records it into sync_work_states.
      await andService.upsertSyncedWorkState(
        const SyncWorkStateEntry(
          workKey: 'rj:RJ246810',
          rjCode: 'RJ246810',
          listenStatus: 'listened',
          userRating: 5,
          reviewText: 'Finished listening on phone',
          reviewUpdatedAtMs: 5000,
          workTitle: 'Cozy Rain Deluxe',
          circleName: 'RainStudio',
          voiceActors: <String>['CV-1', 'CV-2'],
          tags: <String>['雨音', '耳かき'],
          rating: 4.9,
          detailUpdatedAtMs: 5000,
        ),
      );

      final andBytes = await andService.exportSyncBytes();
      final summary = await winService.importSyncBytes(andBytes);
      expect(summary.workStatesMerged, 1);
      expect(updatedTargets, contains((winTarget.targetType.dbValue, winTarget.targetPath)));

      final mergedWinDetail = await winLibRepo.load(winTarget);
      expect(mergedWinDetail, isNotNull);
      expect(mergedWinDetail!.workTitle, 'Cozy Rain Deluxe');
      expect(mergedWinDetail.circleName, 'RainStudio');
      expect(mergedWinDetail.voiceActors, <String>['CV-1', 'CV-2']);
      expect(mergedWinDetail.tags, <String>['雨音', '耳かき']);
      expect(mergedWinDetail.listenStatus, WorkListenStatus.listened);
      expect(mergedWinDetail.userRating, 5);
      expect(mergedWinDetail.reviewText, 'Finished listening on phone');

      // Clearing listenStatus with a newer reviewUpdatedAtMs propagates cleanly.
      await andService.upsertSyncedWorkState(
        const SyncWorkStateEntry(
          workKey: 'rj:RJ246810',
          rjCode: 'RJ246810',
          userRating: 4,
          reviewUpdatedAtMs: 9000,
        ),
      );
      await winService.importSyncBytes(await andService.exportSyncBytes());
      final clearedDetail = await winLibRepo.load(winTarget);
      expect(clearedDetail!.listenStatus, isNull);
      expect(clearedDetail.userRating, 4);
      expect(clearedDetail.reviewText, isEmpty);
      // Detail metadata stays intact when only review was updated!
      expect(clearedDetail.workTitle, 'Cozy Rain Deluxe');
    },
  );

  test(
    'cross-platform .dabackup merge optionally syncs account and portable settings while preserving local paths, and full restore rotates sync deviceId',
    () async {
      final (winDb, andDb) = await openPair('win_portable_src.db', 'and_portable_dst.db');

      await winDb.saveAppSetting('asmr_content_language_v1', 'ja');
      await winDb.saveAsmrVisibleCategoryNames(<String>['popular', 'latest']);
      await winDb.importListeningBatch('win-ledger-b1', <ListeningDayRecord>[
        const ListeningDayRecord(
          date: '2026-11-25',
          totalMs: 1200000,
          works: <ListeningWorkRecord>[],
        ),
      ]);

      // Populate Windows preferences (mix of portable settings + Windows local paths).
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_language': 'ja',
        'themeMode': 'dark',
        'pureBlackTheme': true,
        'appThemeColor': 'indigo',
        'subtitle_font_size': '22',
        'subtitle_positions': <String>[r'D:\Voice\01.wav|120.0'],
        'watched_folders_v1': jsonEncode(<String>[r'D:\Voice']),
        'windows_lan_server_settings_v1': '{"enabled":true,"port":19527}',
        'playback_settings_v1': jsonEncode(<String, Object?>{
          'asmrApiDomain': 'https://api.asmr-200.com',
          'workNameDisplay': 'folderName',
          'asmrDownloadDestinationRoot': r'E:\Downloads\ASMR',
          'pinnedLibraryPaths': <String>[r'D:\Voice\Pinned'],
          'maxCacheBytes': 1024 * 1024 * 1024,
          'networkRouteSettings': <String, Object?>{
            'proxyMode': 'http',
            'proxyHost': '127.0.0.1',
            'proxyPort': 7890,
          },
          'translationSettings': <String, Object?>{
            'provider': 'openAiCompatible',
            'apiBaseUrl': 'https://llm.example.com/v1',
            'model': 'gpt-4o-mini',
            'apiKeyConfigured': true,
          },
          'customEqPresets': <Map<String, Object?>>[
            <String, Object?>{'id': 'eq-win', 'name': 'Warm Voice'},
          ],
        }),
      });
      await AppPreferences.init();

      final winAccountStore = _MemoryAsmrTokenStore(
        token: 'win-jwt-token',
        name: 'alice_pc',
        password: 'secret-password',
      );
      final winBackupService = DataBackupService(
        database: winDb,
        accountStore: winAccountStore,
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/win_sup'),
        platformName: 'windows',
      );
      final winBackup = await winBackupService.exportBackup(
        '${tempDir.path}/win-portable.dabackup',
      );

      // Switch SharedPreferences to Android's local state before merging.
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_language': 'zh',
        'themeMode': 'light',
        'customThemeColor': 0xFF112233,
        'watched_folders_v1': jsonEncode(<String>[
          'content://com.android.externalstorage.documents/tree/primary%3AVoice',
        ]),
        'playback_settings_v1': jsonEncode(<String, Object?>{
          'asmrApiDomain': 'https://api.asmr-300.com',
          'asmrDownloadDestinationRoot':
              'content://com.android.externalstorage.documents/tree/primary%3ADownload',
          'pinnedLibraryPaths': <String>['content://saf/pinned'],
          'maxCacheBytes': 300 * 1024 * 1024,
          'networkRouteSettings': <String, Object?>{'proxyMode': 'system'},
          'translationSettings': <String, Object?>{'apiKeyConfigured': false},
          'customEqPresets': <Map<String, Object?>>[
            <String, Object?>{'id': 'eq-and', 'name': 'Bedside Bass'},
          ],
        }),
      });
      await AppPreferences.init();

      final andAccountStore = _MemoryAsmrTokenStore(
        token: 'old-and-token',
        name: 'bob_phone',
        password: 'old-password',
      );
      final andSyncService = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: andDb),
        platformName: 'android',
      );
      addTearDown(andSyncService.dispose);
      final andBackupService = DataBackupService(
        database: andDb,
        accountStore: andAccountStore,
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/and_sup'),
        platformName: 'android',
      );

      // 1) Default merge (syncAccountAndPortableSettings: false) leaves Android settings & account untouched.
      final mergeOnly = await andBackupService.mergeBackup(
        winBackup.path,
        syncService: andSyncService,
      );
      expect(mergeOnly.accountSynced, isFalse);
      expect(mergeOnly.portableSettingsSynced, isFalse);
      expect(await AppPreferences.getString('app_language'), 'zh');
      expect((await andAccountStore.readCredentials())?['name'], 'bob_phone');
      expect(_daysMap(await andDb.loadListeningDays())['2026-11-25'], 1200000);

      final before = await AppPreferences.snapshot();
      await andDb.saveAsmrVisibleCategoryNames(['local']);
      andAccountStore.failAfterWrite = true;
      final failedOptionalMerge = await andBackupService.mergeBackup(
        winBackup.path,
        syncService: andSyncService,
        syncAccountAndPortableSettings: true,
      );
      expect(failedOptionalMerge.settingsSyncFailed, isTrue);
      expect(failedOptionalMerge.portableSettingsSynced, isFalse);
      expect(failedOptionalMerge.accountSynced, isFalse);
      expect(await AppPreferences.snapshot(), before);
      expect(await andDb.loadAppSetting('asmr_content_language_v1'), isNull);
      expect(await andDb.loadAsmrVisibleCategoryNames(), ['local']);
      expect(await andAccountStore.readToken(), 'old-and-token');
      expect(await andAccountStore.readCredentials(), {'name': 'bob_phone', 'password': 'old-password'});

      // 2) Opt-in merge (syncAccountAndPortableSettings: true) applies portable settings & account, keeping Android paths.
      final mergeWithSettings = await andBackupService.mergeBackup(
        winBackup.path,
        syncService: andSyncService,
        syncAccountAndPortableSettings: true,
      );
      expect(mergeWithSettings.accountSynced, isTrue);
      expect(mergeWithSettings.portableSettingsSynced, isTrue);
      // Listening duration must stay 1,200,000 ms (idempotent on repeated backup merge!).
      expect(_daysMap(await andDb.loadListeningDays())['2026-11-25'], 1200000);

      expect(await AppPreferences.getString('app_language'), 'ja');
      expect(await AppPreferences.getString('themeMode'), 'dark');
      expect(await AppPreferences.getBool('pureBlackTheme'), isTrue);
      expect(await AppPreferences.getString('appThemeColor'), 'indigo');
      expect(AppPreferences.getIntSync('customThemeColor'), isNull);
      expect(await AppPreferences.getString('subtitle_font_size'), '22');
      expect(await AppPreferences.getStringList('subtitle_positions'), isNull);
      expect(
        jsonDecode((await AppPreferences.getString('watched_folders_v1'))!),
        <String>[
          'content://com.android.externalstorage.documents/tree/primary%3AVoice',
        ],
      );
      expect(await AppPreferences.getString('windows_lan_server_settings_v1'), isNull);
      final andPlayback = jsonDecode((await AppPreferences.getString('playback_settings_v1'))!)
              as Map<String, dynamic>;
      expect(andPlayback['asmrApiDomain'], 'https://api.asmr-200.com');
      expect(andPlayback['workNameDisplay'], 'folderName');
      expect(
        andPlayback['asmrDownloadDestinationRoot'],
        'content://com.android.externalstorage.documents/tree/primary%3ADownload',
      );
      expect(andPlayback['pinnedLibraryPaths'], <String>[
        'content://saf/pinned',
      ]);
      expect(andPlayback['maxCacheBytes'], 300 * 1024 * 1024);
      expect((andPlayback['networkRouteSettings'] as Map)['proxyMode'], 'system');
      expect(
        (andPlayback['translationSettings'] as Map)['apiBaseUrl'],
        'https://llm.example.com/v1',
      );
      expect((andPlayback['translationSettings'] as Map)['apiKeyConfigured'], isFalse);
      final presetIds = (andPlayback['customEqPresets'] as List).map((e) => (e as Map)['id'])
          .toSet();
      expect(presetIds, <String>{'eq-and', 'eq-win'});
      expect(await andDb.loadAppSetting('asmr_content_language_v1'), 'ja');
      expect(await andDb.loadAsmrVisibleCategoryNames(), <String>[
        'popular',
        'latest',
      ]);
      expect(await andAccountStore.readToken(), 'win-jwt-token');
      expect((await andAccountStore.readCredentials())?['name'], 'alice_pc');

      // 3) Same-platform full restore onto a second Windows machine rotates active sync deviceId
      // so subsequent sync with the original Windows machine never collides or double-counts!
      final winCloneDbDir = Directory('${tempDir.path}/win_clone_db');
      final winCloneSupport = Directory('${tempDir.path}/win_clone_sup');
      late Database? openedCloneRaw;
      openedCloneRaw = null;
      final winCloneDb = AppDatabase.forTest(
        opener: () async {
          openedCloneRaw = await SqliteDatabase.open(
            '${winCloneDbDir.path}/${AppDatabase.fileName}',
          );
          return openedCloneRaw!;
        },
      );
      addTearDown(() async {
        await winCloneDb.close();
        await openedCloneRaw?.close();
      });
      final winCloneBackupService = DataBackupService(
        database: winCloneDb,
        accountStore: _MemoryAsmrTokenStore(),
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => winCloneSupport,
        databasesPathProvider: () async => winCloneDbDir.path,
        platformName: 'windows',
      );
      await winCloneBackupService.inspectAndStageRestore(winBackup.path);
      final outcome = await winCloneBackupService.applyAtStartup();
      expect(outcome?.succeeded, isTrue);

      final winOrigSync = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: winDb),
        platformName: 'windows',
      );
      final winCloneSync = CrossPlatformSyncService(
        repository: SqliteCrossPlatformSyncRepository(database: winCloneDb),
        platformName: 'windows',
      );
      addTearDown(() {
        winOrigSync.dispose();
        winCloneSync.dispose();
      });

      // Record +600,000 ms new listening on the restored clone.
      await winCloneDb.importListeningBatch('clone-b2', <ListeningDayRecord>[
        const ListeningDayRecord(
          date: '2026-11-25',
          totalMs: 600000,
          works: <ListeningWorkRecord>[],
        ),
      ]);
      final origId = await winDb.loadAppSetting('cross_platform_sync_device_id_v1');
      final cloneBytes = await winCloneSync.exportSyncBytes();
      final cloneId = await winCloneDb.loadAppSetting('cross_platform_sync_device_id_v1');
      expect(cloneId, isNotNull);
      expect(cloneId, isNot(equals(origId)));

      await winOrigSync.importSyncBytes(cloneBytes);
      await winCloneSync.importSyncBytes(await winOrigSync.exportSyncBytes());
      // 1,200,000 (original) + 600,000 (clone delta) = 1,800,000 ms on BOTH!
      expect(_daysMap(await winDb.loadListeningDays())['2026-11-25'], 1800000);
      expect(_daysMap(await winCloneDb.loadListeningDays())['2026-11-25'], 1800000);
    },
  );

  test(
    'mergeBackup rolls back only touched preferences and db settings without touching unrelated keys',
    () async {
      final (sourceDb, targetDb) = await openPair('merge_rb_src.db', 'merge_rb_dst.db');
      await sourceDb.saveAppSetting('asmr_content_language_v1', 'ja');
      await sourceDb.saveAsmrVisibleCategoryNames(const ['cat_backup']);
      await targetDb.saveAppSetting('asmr_content_language_v1', 'zh');
      await targetDb.saveAsmrVisibleCategoryNames(const ['cat_local']);

      SharedPreferences.setMockInitialValues(<String, Object>{
        'themeMode': 'dark',
        'appThemeColor': 'amber',
      });
      await AppPreferences.init();
      final backupFile = await DataBackupService(
        database: sourceDb,
        accountStore: _MemoryAsmrTokenStore(token: 'backup-token'),
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/rb_exp')..createSync(),
        platformName: 'windows',
      ).exportBackup('${tempDir.path}/rb_source.dabackup');

      SharedPreferences.setMockInitialValues(<String, Object>{
        'themeMode': 'light',
        'appThemeColor': 'blue',
        'customThemeColor': 0xFF112233,
        'asmr_download_tasks_v1': 'concurrent-untouched-payload',
      });
      await AppPreferences.init();

      final failingStore = _MemoryAsmrTokenStore()..failBeforeWrite = true;
      final sync = syncService(targetDb);
      final targetService = DataBackupService(
        database: targetDb,
        accountStore: failingStore,
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/rb_imp')..createSync(),
        platformName: 'android',
      );

      failingStore.failOnExport = true;
      final snapshotFailure = await targetService.mergeBackup(
        backupFile.path,
        syncService: sync,
        syncAccountAndPortableSettings: true,
      );
      expect(snapshotFailure.settingsSyncFailed, isTrue);
      expect(snapshotFailure.portableSettingsSynced, isFalse);
      expect(snapshotFailure.accountSynced, isFalse);
      expect(await AppPreferences.getString('themeMode'), 'light');
      failingStore.failOnExport = false;
      final failedOptionalMerge = await targetService.mergeBackup(
        backupFile.path,
        syncService: sync,
        syncAccountAndPortableSettings: true,
      );
      expect(failedOptionalMerge.settingsSyncFailed, isTrue);

      expect(await AppPreferences.getString('themeMode'), 'light');
      expect(await AppPreferences.getString('appThemeColor'), 'blue');
      expect(AppPreferences.getIntSync('customThemeColor'), 0xFF112233);
      expect(
        await AppPreferences.getString('asmr_download_tasks_v1'),
        'concurrent-untouched-payload',
      );
      expect(await targetDb.loadAppSetting('asmr_content_language_v1'), 'zh');
      expect(await targetDb.loadAsmrVisibleCategoryNames(), ['cat_local']);
    },
  );

  test(
    'mergeBackup without backup account ignores broken local secure storage and tracks customThemeColor removal',
    () async {
      final (sourceDb, targetDb) = await openPair('merge_noacc_src.db', 'merge_noacc_dst.db');
      SharedPreferences.setMockInitialValues(<String, Object>{
        'appThemeColor': 'blue',
      });
      await AppPreferences.init();
      final backupFile = await DataBackupService(
        database: sourceDb,
        accountStore: _MemoryAsmrTokenStore(),
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/noacc_exp')..createSync(),
        platformName: 'windows',
      ).exportBackup('${tempDir.path}/noacc_source.dabackup');

      SharedPreferences.setMockInitialValues(<String, Object>{
        'appThemeColor': 'blue',
        'customThemeColor': 0xFF445566,
      });
      await AppPreferences.init();

      final brokenLocalStore = _MemoryAsmrTokenStore()..failOnExport = true;
      final sync = syncService(targetDb);
      final result = await DataBackupService(
        database: targetDb,
        accountStore: brokenLocalStore,
        appVersionProvider: _testSyncAppVersion,
        supportDirectoryProvider: () async => Directory('${tempDir.path}/noacc_imp')..createSync(),
        platformName: 'android',
      ).mergeBackup(
        backupFile.path,
        syncService: sync,
        syncAccountAndPortableSettings: true,
      );

      expect(result.accountSynced, isFalse);
      expect(result.portableSettingsSynced, isTrue);
      expect(AppPreferences.getIntSync('customThemeColor'), isNull);
    },
  );
}

class _RecordingWebDavUploads extends WebDavClient {
  _RecordingWebDavUploads(
    Uri baseUri, {
    this.peerBytes,
    this.failedPeers = const {},
  }) : super(baseUri: baseUri);

  final Uint8List? peerBytes;
  final Map<String, Uint8List?> failedPeers;
  final uploads = <Uri, Uint8List>{};
  int uploadCount = 0;
  int downloads = 0;
  int failedPeerDownloads = 0;

  @override
  Future<void> ensureDirectory(Uri directoryUri) async {}

  @override
  Future<List<WebDavEntry>> listDirectory(
    Uri directoryUri, {
    int depth = 1,
    bool includeSelf = false,
    int maxResponseBytes = 16 * 1024 * 1024,
  }) async => [
    for (final entry in uploads.entries)
      WebDavEntry(
        uri: entry.key,
        name: entry.key.pathSegments.last,
        isDirectory: false,
        contentLength: entry.value.length,
      ),
    for (final name in failedPeers.keys)
      WebDavEntry(
        uri: directoryUri.resolve(name),
        name: name,
        isDirectory: false,
        etag: 'failed-peer-etag',
      ),
    if (peerBytes != null)
      WebDavEntry(
        uri: directoryUri.resolve('peer.dasync'),
        name: 'peer.dasync',
        isDirectory: false,
        etag: 'same-etag',
      ),
  ];

  @override
  Future<Uint8List> getBytes(
    Uri fileUri, {
    int maxBytes = 64 * 1024 * 1024,
  }) async {
    if (uploads.containsKey(fileUri)) return uploads[fileUri]!;
    final peer = fileUri.pathSegments.last;
    if (failedPeers.containsKey(peer)) {
      failedPeerDownloads++;
      return failedPeers[peer] ??
          (throw WebDavException('Peer removed', statusCode: 404, uri: fileUri));
    }
    downloads++;
    return peerBytes!;
  }

  @override
  Future<void> putBytesAtomic(
    Uri fileUri,
    Uint8List bytes, {
    String? expectedEtag,
    bool createOnly = false,
  }) async {
    uploadCount++;
    uploads[fileUri] = bytes;
  }
}

class _MemoryAsmrTokenStore extends SecureAsmrTokenStore {
  bool failAfterWrite = false;
  bool failBeforeWrite = false;
  bool failOnExport = false;
  _MemoryAsmrTokenStore({this.token, this.name, this.password});

  String? token;
  String? name;
  String? password;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<AsmrAccountBackupSnapshot> exportBackupSnapshot() async {
    if (failOnExport) {
      throw const FormatException('corrupt_local_secure_storage');
    }
    return AsmrAccountBackupSnapshot(
      token: token,
      name: name,
      password: password,
      createdAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<Map<String, String>?> readCredentials() async {
    if (name != null && password != null && name!.isNotEmpty) {
      return <String, String>{'name': name!, 'password': password!};
    }
    return null;
  }

  @override
  Future<void> replaceFromBackup(AsmrAccountBackupSnapshot snapshot) async {
    if (failBeforeWrite) {
      failBeforeWrite = false;
      throw StateError('account_write_failed');
    }
    token = snapshot.token;
    name = snapshot.name;
    password = snapshot.password;
    if (failAfterWrite) {
      failAfterWrite = false;
      throw StateError('account_write');
    }
  }
}

Future<AppVersionInfo> _testSyncAppVersion() async =>
    const AppVersionInfo(versionName: '1.0.0', buildNumber: 100);

class _PausedPeerWebDav extends _RecordingWebDavUploads {
  _PausedPeerWebDav(super.baseUri, Uint8List bytes) : super(peerBytes: bytes);

  final getStarted = Completer<void>();
  final finishGet = Completer<void>();

  @override
  Future<Uint8List> getBytes(
    Uri fileUri, {
    int maxBytes = 64 * 1024 * 1024,
  }) async {
    getStarted.complete();
    await finishGet.future;
    return super.getBytes(fileUri, maxBytes: maxBytes);
  }
}
