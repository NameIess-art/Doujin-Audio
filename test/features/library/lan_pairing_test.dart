import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/work_collection/application/collection_controller.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_work.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_collection_store.dart';
import 'package:doujin_audio/core/network/remote_source_headers.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/library/application/lan_media_server_service.dart';
import 'package:doujin_audio/features/library/application/lan_pairing.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_cross_platform_sync_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

typedef _Device = ({
  LanMediaServerService server,
  RemoteLibraryController remote,
  CrossPlatformSyncService sync,
  AppDatabase db,
  Map<String, String> secrets,
});

void main() {
  late Directory temp;
  late DateTime now;
  final nearby = <LanDiscoveredServer>[];

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lan_pairing_');
    now = DateTime.now();
    nearby.clear();
  });
  tearDown(() => temp.delete(recursive: true));

  Future<_Device> device(
    String name,
    String pin, {
    bool syncEnabled = false,
    bool requireAccessCode = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await AppPreferences.init();
    final dir = await Directory(p.join(temp.path, name)).create();
    final raw = await SqliteDatabase.open(
      p.join(dir.path, 'library.db'),
    );
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    final db = AppDatabase.test(raw);
    final file = await File(
      p.join(dir.path, '$name.mp3'),
    ).writeAsBytes([1, 2, 3]);
    final library = LibraryService();
    library.library.add(
      MusicTrack(
        path: file.path,
        displayName: name,
        groupTitle: name,
        groupKey: file.path,
        groupSubtitle: '',
        isSingle: true,
      ),
    );
    library.groupOrder.add(file.path);
    library.rebuildLibraryIndexes();
    final facade = LibraryFacade.create(
      databaseRepository: SqliteLibraryRepository(database: db),
      jsonDocumentStore: DefaultJsonDocumentStore(),
      service: library,
    );
    facade.configureCoverArtworkRuntime(
      isActiveCoverKey: (_) => false,
      onActiveCoverChanged: () {},
    );
    addTearDown(facade.dispose);
    final sync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: db),
      platformName: name,
      deviceName: name,
    );
    addTearDown(sync.dispose);
    final secrets = <String, String>{'windows_lan_server_access_code_v1': pin};
    Future<void> write(String key, String? value) async {
      if (value == null) {
        secrets.remove(key);
      } else {
        secrets[key] = value;
      }
    }

    final server = LanMediaServerService(
      library: facade,
      syncService: sync,
      serverName: name,
      collectionStore: SqliteCollectionStore(db),
      bindAddress: InternetAddress.loopbackIPv4,
      enableDiscovery: false,
      allowNonWindowsForTest: true,
      readSecret: (key) async => secrets[key],
      writeSecret: write,
    );
    addTearDown(() async {
      await server.stopForShutdown(fastShutdown: true);
      server.dispose();
    });
    await server.updateSettings(
      LanServerSettings(
        enabled: true,
        port: 0,
        allowSync: syncEnabled,
        requireAccessCode: requireAccessCode,
        allowRemoteEdit: false,
      ),
    );
    final remote = RemoteLibraryController(
      syncService: sync,
      lanServer: server,
      clock: () => now,
      headerRegistry: RemoteSourceHeaderRegistry(),
      readSecret: (key) async => secrets[key],
      writeSecret: write,
      supportDirectoryProvider: () async => dir,
      discoverPeers: () async => nearby,
    );
    addTearDown(remote.dispose);
    await remote.initialize();
    return (server: server, remote: remote, sync: sync, db: db, secrets: secrets);
  }

  String url(_Device d) => 'http://127.0.0.1:${d.server.boundPort}';
  Future<RemoteMediaSource> pair(_Device a, _Device b, {String? code}) =>
      a.remote.addOrUpdateSource(
        name: b.server.serverName,
        type: RemoteMediaSourceType.windowsLan,
        baseUrl: url(b),
        secret: code ?? b.server.accessCode,
      );

  for (final delayed in [false, true]) {
    test(
      'Android adds public Windows source, delayed sharing=$delayed',
      () async {
        final a = await device('android', '123456', requireAccessCode: false);
        final b = await device(
          'windows',
          '654321',
          requireAccessCode: false,
          syncEnabled: true,
        );
        if (delayed) {
          await a.server.updateSettings(
            a.server.settings.copyWith(enabled: false),
          );
        }
        if (!delayed) {
          await expectLater(
            pair(a, b, code: '000000'),
            throwsA(isA<HttpException>()),
          );
          expect(b.remote.sources, isEmpty);
        }
        final source = await a.remote.addOrUpdateSource(
          name: 'windows',
          type: RemoteMediaSourceType.windowsLan,
          baseUrl: url(b),
        );
        if (delayed) {
          expect(b.remote.sources, isEmpty);
          await a.server.updateSettings(
            a.server.settings.copyWith(enabled: true),
          );
          await a.remote.checkPairedDevices();
        }
        expect(b.remote.sources, hasLength(1));
        expect(a.remote.sources.single.id, source.id);
        expect(b.remote.sources.single.lanServerId, a.server.serverId);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (a.remote.connectedLanWorks.isEmpty ||
            b.remote.connectedLanWorks.isEmpty) {
          if (DateTime.now().isAfter(deadline)) fail('Missing remote catalog');
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(b.remote.connectedLanWorks.single.title, 'android');
        expect(a.remote.connectedLanWorks.single.title, 'windows');
        await expectLater(
          a.remote.syncWithLanSource(source.id),
          throwsStateError,
        );
        // Finish the public catalog request before revoking public access.
        await a.remote.refreshSource(source.id);
        await b.server.updateSettings(
          b.server.settings.copyWith(requireAccessCode: true),
        );
        final key = a.secrets.values
            .map(LanPairing.keyOf)
            .whereType<String>()
            .single;
        final token = LanPairing.token(
          key,
          a.server.serverId,
          b.server.serverId,
        );
        expect(
          b.server.pairing.expectedToken(b.server.serverId, token),
          isNull,
        );
        now = now.add(const Duration(seconds: 20));
        expect(await a.remote.probeSourceConnection(source.id), isFalse);
        await expectLater(
          a.remote.refreshSource(source.id),
          throwsA(isA<HttpException>()),
        );
      },
    );
  }

  test('first remote favorite syncs to its exact local owner in both directions', () async {
    final phone = await device('android', '123456', syncEnabled: true);
    final pc = await device('windows', '654321', syncEnabled: true);
    await pair(phone, pc);
    final controllers = <String, CollectionController>{};
    final originals = <String, CollectionWork>{};
    for (final d in [phone, pc]) {
      final name = d.server.serverName;
      final work = CollectionWork.local(
        AudioDetailTarget.singleAudioFile(p.join(temp.path, name, '$name.mp3')),
        title: name,
      );
      originals[name] = work;
      final controller = CollectionController(
        SqliteCollectionStore(d.db),
        catalog: () => [work],
        localCollectionId: d.server.collectionIdForTarget,
        onMembershipChanged: d.remote.scheduleCollectionSync,
        connectedWorks: () => d.remote.connectedLanWorks,
      );
      addTearDown(controller.dispose);
      controllers[name] = controller;
      await controller.settled;
    }
    Future<void> waitForSync(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (!done() || phone.sync.isSyncing || pc.sync.isSyncing) {
        if (DateTime.now().isAfter(deadline)) fail('Collection did not sync');
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }

    for (final (viewer, owner) in [(phone, pc), (pc, phone)]) {
      final source = viewer.remote.sources.single;
      final work = (await viewer.remote.refreshSource(source.id)).single;
      expect(work.rjCode, isEmpty);
      expect(viewer.remote.canCollectRemoteWork(work), isTrue);
      final remote = CollectionWork.remote(work);
      final sender = controllers[viewer.server.serverName]!;
      final receiver = controllers[owner.server.serverName]!;
      final original = originals[owner.server.serverName]!;
      final group = await sender.saveGroup(owner.server.serverName);
      await sender.setMembership([remote], {group: true});
      expect(sender.group(group)!.items.single.work.lan?.workId, work.workId);
      await waitForSync(() => receiver.group(group)?.items.isNotEmpty == true);
      final local = receiver.group(group)!.items.single.work;
      expect(local.isLocal, isTrue);
      expect(local.target, original.target);
      expect(receiver.contains(original), isTrue);
      await receiver.setMembership([original], {group: true});
      expect(receiver.group(group)!.items, hasLength(1));
      await receiver.setMembership([original], {group: false});
      await waitForSync(() => !sender.contains(remote));
      expect(sender.group(group)!.items, isEmpty);
    }
  });

  test('paired Windows detects phone metadata permission changes', () async {
    final phone = await device('android', '123456');
    final desktop = await device('windows', '654321');
    await pair(phone, desktop);
    await desktop.remote.checkPairedDevices();
    expect(desktop.remote.sources.single.canEditMetadata, isFalse);
    for (final enabled in [true, false]) {
      await phone.server.updateSettings(
        phone.server.settings.copyWith(allowRemoteMetadataEdit: enabled),
      );
      now = now.add(const Duration(seconds: 20));
      await desktop.remote.checkPairedDevices();
      expect(desktop.remote.sources.single.canEditMetadata, enabled);
      expect(desktop.remote.sources.single.allowEdit, isFalse);
    }
  });

  test(
    'one PIN adds both catalogs, concurrent sync merges both ledgers and deletion revokes access',
    () async {
      final a = await device('android', '123456');
      final b = await device('windows', '654321');
      await expectLater(
        pair(a, b, code: '000000'),
        throwsA(isA<HttpException>()),
      );
      expect(a.remote.sources, isEmpty);
      expect(b.remote.sources, isEmpty);
      final forward = await pair(a, b);
      final reverse = b.remote.sources.single;
      expect(reverse.lanServerId, a.server.serverId);
      expect(a.remote.isPaired(forward), isTrue);
      expect(b.remote.isPaired(reverse), isTrue);
      expect(
        (await a.remote.refreshSource(forward.id)).single.title,
        'windows',
      );
      expect(
        (await b.remote.refreshSource(reverse.id)).single.title,
        'android',
      );
      expect(a.remote.connectedLanWorks.single.title, 'windows');
      expect(b.remote.connectedLanWorks.single.title, 'android');
      expect(
        await AppPreferences.getString('remote_media_sources_v1'),
        isNot(contains('lan-pair-v1:')),
      );
      expect(a.secrets.values, isNot(contains('654321')));
      expect(b.secrets.values, isNot(contains('123456')));
      await expectLater(
        pair(b, a),
        throwsA(RemoteMediaSourceConflict.duplicate),
      );
      await expectLater(
        a.remote.syncWithLanSource(forward.id),
        throwsStateError,
      );
      await a.remote.setLanSyncEnabled(true);
      await a.remote.checkPairedDevices();
      expect(a.server.settings.allowSync, isTrue);
      await expectLater(
        a.remote.syncWithLanSource(forward.id),
        throwsStateError,
      );
      await b.remote.setLanSyncEnabled(true);
      await b.remote.checkPairedDevices();
      await a.remote.refreshSource(forward.id);
      await b.remote.refreshSource(reverse.id);
      for (final d in [a, b]) {
        await d.db.importListeningBatch(d.server.serverName, [
          ListeningDayRecord(
            date: '2026-10-10',
            totalMs: d == a ? 1000 : 2000,
            works: const [],
          ),
        ]);
      }
      await Future.wait([
        a.remote.syncWithLanSource(forward.id),
        b.remote.syncWithLanSource(reverse.id),
      ]).timeout(const Duration(seconds: 8));
      for (final d in [a, b]) {
        expect((await d.db.loadListeningDays()).single['milliseconds'], 3000);
      }
      await b.remote.removeSource(reverse.id);
      now = now.add(const Duration(seconds: 20));
      expect(await a.remote.probeSourceConnection(forward.id), isFalse);
      expect(a.remote.connectedLanWorks, isEmpty);
      await expectLater(
        a.remote.refreshSource(forward.id),
        throwsA(isA<HttpException>()),
      );
      expect(b.remote.sources, isEmpty);
    },
  );

  test(
    'pairing alone loads both catalogs and automatically exchanges data',
    () async {
      final a = await device('windows', '123456', syncEnabled: true);
      final b = await device('android', '654321', syncEnabled: true);
      await a.db.importListeningBatch('windows-first', const [
        ListeningDayRecord(date: '2026-10-11', totalMs: 2000, works: []),
      ]);
      await b.db.importListeningBatch('android-first', const [
        ListeningDayRecord(date: '2026-10-11', totalMs: 1000, works: []),
      ]);
      await pair(a, b);
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      for (final d in [a, b]) {
        while (d.remote.connectedLanWorks.isEmpty ||
            (await d.db.loadListeningDays()).single['milliseconds'] != 3000) {
          if (DateTime.now().isAfter(deadline)) {
            fail('Did not automatically connect ${d.server.serverName}');
          }
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(d.remote.sources, hasLength(1));
        expect(
          d.remote.connectedLanWorks.single.title,
          d == a ? 'android' : 'windows',
        );
      }
    },
  );

  test(
    'Windows initiates, rediscovery requires proof and preserves the source ID',
    () async {
      final a = await device('windows', '123456');
      final b = await device('android', '654321');
      final source = await pair(a, b);
      await a.remote.refreshSource(source.id);
      await b.remote.refreshSource(b.remote.sources.single.id);
      final previous = b.server.boundPort!;
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => other.close(force: true));
      final credentials = <String?>[];
      other.listen((request) {
        credentials.add(request.headers.value(HttpHeaders.authorizationHeader));
        request.response.write(jsonEncode({'serverId': b.server.serverId}));
        request.response.close();
      });
      LanDiscoveredServer found(int port) => LanDiscoveredServer(
        serverId: b.server.serverId,
        name: 'android',
        host: '127.0.0.1',
        port: port,
        authRequired: true,
        allowSync: false,
      );
      await b.server.updateSettings(b.server.settings.copyWith(enabled: false));
      nearby.add(found(other.port));
      now = now.add(const Duration(seconds: 20));
      await a.remote.checkPairedDevices();
      expect(a.remote.isSourceOffline(source.id), isTrue);
      expect(a.remote.sources.single.baseUrl, source.baseUrl);
      expect(credentials, [null]);
      final reserve = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = reserve.port;
      await reserve.close();
      expect(port, isNot(previous));
      await b.server.updateSettings(
        b.server.settings.copyWith(enabled: true, port: port),
      );
      nearby.add(found(port));
      await a.remote.checkPairedDevices();
      expect(a.remote.sources.single.id, source.id);
      expect(a.remote.sources.single.baseUrl, url(b));
      expect(a.remote.connectedLanWorks.single.title, 'android');
      expect(b.remote.sources, hasLength(1));
      expect(credentials, everyElement(isNull));
    },
  );
}
