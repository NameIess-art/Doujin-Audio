import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/library/application/lan_media_server_service.dart';
import 'package:doujin_audio/features/library/application/lan_upload_transfer.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const enabled = LanServerSettings(enabled: true, port: 0);
  final host = InternetAddress.loopbackIPv4;

  test(
    'disk pauses reach the producer and both upload clocks cancel input',
    () async {
      for (final idle in [true, false]) {
        final body = StreamController<List<int>>(sync: true);
        final transfer = LanUploadTransfer(
          idleTimeout: idle ? Duration.zero : const Duration(minutes: 1),
          deadline: idle ? const Duration(minutes: 1) : Duration.zero,
        );
        final ended = Completer<void>();
        final subscription = body.stream
            .transform(transfer)
            .listen((_) {}, onDone: ended.complete);
        body.add([1]);
        subscription.pause();
        expect(body.isPaused, isTrue);
        body.add([2]);
        expect(transfer.received, 1);
        subscription.resume();
        await Future<void>.value();
        expect(transfer.received, 2);
        transfer.checkActive();
        await ended.future.timeout(const Duration(seconds: 2));
        expect(transfer.checkActive, throwsA(isA<TimeoutException>()));
        await transfer.dispose();
        expect(body.hasListener, isFalse);
        await subscription.cancel();
        await body.close();
      }
    },
  );

  group('LAN concurrency', () {
    late Directory root;
    late CrossPlatformSyncService sync;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      root = await Directory.systemTemp.createTemp('lan_races_');
      addTearDown(() => root.delete(recursive: true));
      sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
    });

    Future<LanMediaServerService> createServer({
      Future<HttpServer> Function(InternetAddress, int)? bind,
      Duration idle = const Duration(seconds: 30),
    }) async {
      final raw = await SqliteDatabase.open(p.join(root.path, 'library.db'));
      addTearDown(raw.close);
      await AppDatabase.createSchemaForTest(raw);
      final library = LibraryFacade.create(
        databaseRepository: SqliteLibraryRepository(
          database: AppDatabase.test(raw),
        ),
        jsonDocumentStore: DefaultJsonDocumentStore(),
        service: LibraryService()..addWatchedFolder(root.path),
      );
      addTearDown(library.dispose);
      final server = LanMediaServerService(
        library: library,
        syncService: sync,
        bindAddress: host,
        bindServer: bind,
        uploadIdleTimeout: idle,
        enableDiscovery: false,
        allowNonWindowsForTest: true,
        readSecret: (_) async => '123456',
        writeSecret: (_, _) async {},
      );
      addTearDown(() async {
        await server.stopForShutdown(fastShutdown: true);
        server.dispose();
      });
      return server;
    }

    test(
      'superseded binds and shutdown release every listening port',
      () async {
        final bound = Completer<int>();
        final release = Completer<void>();
        final server = await createServer(
          bind: (address, port) async {
            final socket = await HttpServer.bind(address, port);
            if (!bound.isCompleted) {
              bound.complete(socket.port);
              await release.future;
            }
            return socket;
          },
        );
        final first = server.updateSettings(enabled);
        final port = await bound.future;
        final stop = server.updateSettings(enabled.copyWith(enabled: false));
        final restart = server.updateSettings(enabled);
        release.complete();
        await Future.wait([first, stop, restart]);
        expect(server.isRunning, isTrue);
        final active = server.boundPort!;
        await server.stopForShutdown();
        for (final released in {port, active}) {
          final probe = await ServerSocket.bind(host, released);
          await probe.close();
        }
      },
    );

    test(
      'restart rolls back interrupted replacement, cleans orphaned part, and preserves unrelated bak files',
      () async {
        final server = await createServer();
        final dir = await Directory(p.join(root.path, 'work')).create();
        final dest = File(p.join(dir.path, 'track.mp3'));
        final unrelatedBak = File('${dest.path}.doujin.replace.bak');
        await unrelatedBak.writeAsString('user-owned-unrelated');
        for (final committed in [false, true]) {
          final backup = File('${dest.path}.tx123.doujin.replace.bak');
          final part = File('${dest.path}.tx123.part');
          await backup.writeAsString('old');
          await part.writeAsString('partial-512m');
          if (committed) await dest.writeAsString('new');
          await AppPreferences.setString(
            'lan_pending_replacement_v1',
            jsonEncode({
              'destination': dest.path,
              'backup': backup.path,
              'part': part.path,
            }),
          );
          await server.updateSettings(enabled);
          expect(await dest.readAsString(), committed ? 'new' : 'old');
          expect(await backup.exists(), isFalse);
          expect(await part.exists(), isFalse);
          expect(await unrelatedBak.readAsString(), 'user-owned-unrelated');
          expect(
            await AppPreferences.getString('lan_pending_replacement_v1'),
            isNull,
          );
          await server.updateSettings(enabled.copyWith(enabled: false));
        }
      },
    );

    for (final shutdown in [true, false]) {
      test(
        'a stalled upload releases its stage and lock on ${shutdown ? "shutdown" : "timeout"}',
        () async {
          final server = await createServer(
            idle: shutdown
                ? const Duration(minutes: 1)
                : const Duration(seconds: 1),
          );
          await server.updateSettings(enabled);
          final folder = await Directory(p.join(root.path, 'work')).create();
          final dest = File(p.join(folder.path, 'track.mp3'));
          final backup = File('${dest.path}.tx-stalled.doujin.replace.bak');
          await backup.writeAsString('old');
          await AppPreferences.setString(
            'lan_pending_replacement_v1',
            jsonEncode({'destination': dest.path, 'backup': backup.path}),
          );
          final socket = await Socket.connect(host, server.boundPort!);
          addTearDown(socket.destroy);
          const headers =
              'Authorization: Bearer 123456\r\nx-work-folder: work\r\nx-relative-path: track.mp3\r\n';
          socket.write(
            'POST /api/v1/works/upload HTTP/1.1\r\nHost: localhost\r\n${headers}Content-Length: 10\r\n\r\na',
          );
          await socket.flush();
          bool staging() =>
              folder.listSync().any((file) => file.path.endsWith('.part'));
          await Future.doWhile(() async {
            await Future<void>.delayed(const Duration(milliseconds: 5));
            return !staging();
          }).timeout(const Duration(seconds: 5));
          if (shutdown) {
            await server
                .updateSettings(enabled.copyWith(enabled: false))
                .timeout(const Duration(seconds: 5));
            await server.updateSettings(enabled);
          } else {
            final status = await socket
                .cast<List<int>>()
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .first
                .timeout(const Duration(seconds: 5));
            expect(status, contains('408'));
          }
          expect(staging(), isFalse);
          expect(await dest.readAsString(), 'old');
          final client = HttpClient();
          addTearDown(() => client.close(force: true));
          final request = await client.postUrl(
            Uri.parse(
              'http://127.0.0.1:${server.boundPort}/api/v1/works/upload',
            ),
          );
          request.headers.set('Authorization', 'Bearer 123456');
          request.headers.set('x-work-folder', 'work');
          request.headers.set('x-relative-path', 'track.mp3');
          request.write('complete');
          final response = await request.close();
          await response.drain<void>();
          expect(response.statusCode, 200);
          expect(await dest.readAsString(), 'complete');
          expect(folder.listSync(), hasLength(1));
        },
      );
    }

    Future<HttpServer> peer({Future<void> Function()? beforeListing}) async {
      final server = await HttpServer.bind(host, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        switch (request.uri.path) {
          case '/api/v1/info':
            response.write('{"serverId":"peer","allowEdit":true}');
          case '/api/v1/works':
            await beforeListing?.call();
            response.write(
              '{"works":[{"workId":"keep","title":"K"},{"workId":"delete","title":"D"}]}',
            );
          case '/api/v1/works/pin':
            response.write('{"pinnedWorkIds":["keep"]}');
          default:
            response.write('{}');
        }
        await response.close();
      });
      return server;
    }

    test(
      'late LAN listing preserves concurrent delete and pin in memory and on disk',
      () async {
        final started = Completer<void>();
        final finish = Completer<void>();
        var hold = false;
        final server = await peer(
          beforeListing: () async {
            if (hold) {
              started.complete();
              await finish.future;
            }
          },
        );
        final controller = RemoteLibraryController(
          syncService: sync,
          supportDirectoryProvider: () async => root,
          readSecret: (_) async => null,
          writeSecret: (_, _) async {},
        );
        addTearDown(controller.dispose);
        final source = await controller.addOrUpdateSource(
          name: 'LAN',
          type: RemoteMediaSourceType.windowsLan,
          baseUrl: 'http://127.0.0.1:${server.port}',
        );
        final id = source.id;
        await controller.refreshSource(id);
        hold = true;
        final refresh = controller.refreshSource(id);
        await started.future;
        try {
          await controller.toggleWorksPinned(id, ['keep']);
          await controller.commitRemoveWorks(id, ['delete']);
        } finally {
          finish.complete();
        }
        expect((await refresh).single.workId, 'keep');
        expect(controller.worksFor(id).single.isPinned, isTrue);
        final cache = File(
          p.join(root.path, 'remote_source_catalogs', '$id.json'),
        );
        final records = jsonDecode(await cache.readAsString()) as List<Object?>;
        expect(records.single, containsPair('workId', 'keep'));
        expect(records.single, containsPair('isPinned', true));
      },
    );

    test(
      'removal waits for credential writes and rejects stale queued edits',
      () async {
        final started = Completer<void>();
        final finish = Completer<void>();
        final server = await peer();
        final secrets = <String, String>{};
        final controller = RemoteLibraryController(
          syncService: sync,
          supportDirectoryProvider: () async => root,
          readSecret: (key) async => secrets[key],
          writeSecret: (key, value) async {
            if (value == 'updated') {
              started.complete();
              await finish.future;
            }
            if (value == null) {
              secrets.remove(key);
            } else {
              secrets[key] = value;
            }
          },
        );
        addTearDown(controller.dispose);
        Future<RemoteMediaSource> save(String secret, [String? id]) =>
            controller.addOrUpdateSource(
              id: id,
              name: 'LAN',
              type: RemoteMediaSourceType.windowsLan,
              baseUrl: 'http://127.0.0.1:${server.port}',
              secret: secret,
            );
        final id = (await save('initial')).id;
        await controller.refreshSource(id);
        final update = save('updated', id);
        await started.future;
        final removal = controller.removeSource(id);
        final stale = expectLater(save('stale', id), throwsStateError);
        await Future<void>.delayed(Duration.zero);
        try {
          expect(secrets.values.single, 'initial');
        } finally {
          finish.complete();
        }
        await update;
        await removal;
        await stale;
        expect(controller.sources, isEmpty);
        expect(secrets, isEmpty);
        expect(await AppPreferences.getString('remote_media_sources_v1'), '[]');
      },
    );
  });
}
