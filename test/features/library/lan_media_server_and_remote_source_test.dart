import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/cross_platform_media_identity.dart';
import 'package:doujin_audio/core/media/time_segment_label.dart';
import 'package:doujin_audio/core/media/dlsite_metadata.dart';
import 'package:doujin_audio/core/media/media_file_support.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/network/remote_source_headers.dart';
import 'package:doujin_audio/core/network/webdav_client.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/features/library/presentation/remote_library_work_detail.dart';
import 'package:doujin_audio/features/library/application/lan_media_server_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/application/webdav_media_source_adapter.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/features/player/application/playback_session_launcher.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_cross_platform_sync_repository.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/features/work_collection/application/collection_controller.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_work.dart';
import 'package:flutter/services.dart';

import '../../support/test_collection_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _CountingLibraryService extends LibraryService {
  int groupKeyReads = 0;

  @override
  List<String> get activeGroupKeys {
    groupKeyReads++;
    return super.activeGroupKeys;
  }
}

class _RecordingPlaybackLauncher implements PlaybackSessionLauncher {
  List<MusicTrack> lastTracks = const <MusicTrack>[];
  MusicTrack? addedTrack;

  @override
  Future<bool> playDirect(
    FutureOr<List<MusicTrack>> tracks, {
    int startIndex = 0,
    SessionLoopMode loopMode = SessionLoopMode.folderSequential,
  }) async {
    lastTracks = await tracks;
    return true;
  }

  @override
  Future<bool> addTrackToPlaylist(
    MusicTrack track, {
    List<MusicTrack>? workTracks,
  }) async {
    addedTrack = track;
    return true;
  }

  @override
  Future<bool> launchQueue(
    List<MusicTrack> tracks, {
    bool? autoPlay,
    required SessionLoopMode loopMode,
  }) async {
    lastTracks = tracks;
    return true;
  }
}

Map<String, int> _daysMap(List<Map<String, Object?>> rows) => <String, int>{
  for (final row in rows)
    row['date']! as String: (row['milliseconds']! as num).toInt(),
};

class _CatalogWebDav extends WebDavClient {
  _CatalogWebDav({
    Uri? baseUri,
    this.beforeListing,
    this.beforeSidecar,
    this.beforeWorkTree,
    this.workEntries,
  }) : super(baseUri: baseUri ?? Uri.parse('https://dav.example.test/audio/'));

  final Future<void>? beforeListing;
  final Future<void>? beforeSidecar;
  final Future<void> Function()? beforeWorkTree;
  final Future<List<WebDavEntry>> Function(Uri)? workEntries;
  int listings = 0;
  int sidecarReads = 0;
  String? sidecarEtag;
  String? folderName;
  int count = 120;
  int writes = 0;
  int moves = 0;
  Uri? lastMoveDestination;
  bool failSidecarRead = false;
  bool failWrite = false;
  String? lastEtag;
  String sidecar =
      '{"schemaVersion":1,"type":"audio-detail",'
      '"workTitle":"Saved title","tags":["Saved tag"]}';

  @override
  Future<List<WebDavEntry>> listDirectory(
    Uri directoryUri, {
    int depth = 1,
    bool includeSelf = false,
    int maxResponseBytes = 16 * 1024 * 1024,
  }) async {
    listings++;
    if (directoryUri != baseUri) {
      await beforeWorkTree?.call();
      if (workEntries case final list?) return list(directoryUri);
      return [
        for (final name in ['track.mp3', 'track.srt', 'cover.png'])
          WebDavEntry(
            uri: directoryUri.resolve(name),
            name: name,
            isDirectory: false,
          ),
      ];
    }
    if (beforeListing case final pending?) await pending;
    return [
      for (var i = 100000; i < 100000 + count; i++)
        WebDavEntry(
          uri: directoryUri.resolve('${folderName ?? 'RJ$i'}/'),
          name: folderName ?? 'RJ$i',
          isDirectory: true,
        ),
    ];
  }

  @override
  Future<({Uint8List? bytes, String? etag, bool notModified})> getFile(
    Uri fileUri, {
    required int maxBytes,
    String? ifNoneMatch,
  }) async {
    sidecarReads++;
    if (beforeSidecar case final pending?) await pending;
    if (failSidecarRead) {
      throw WebDavException('Temporary failure', statusCode: 503, uri: fileUri);
    }
    return (
      bytes: Uint8List.fromList(utf8.encode(sidecar)),
      etag: sidecarEtag,
      notModified: false,
    );
  }

  @override
  Future<void> putBytesAtomic(
    Uri fileUri,
    Uint8List bytes, {
    String? expectedEtag,
    bool createOnly = false,
  }) async {
    writes++;
    if (failWrite) throw const WebDavException('failed', statusCode: 503);
    lastEtag = expectedEtag;
    if (fileUri.path.endsWith('.json')) sidecar = utf8.decode(bytes);
  }

  @override
  Future<void> moveUri({
    required Uri sourceUri,
    required Uri destinationUri,
    bool overwrite = false,
  }) async {
    moves++;
    lastMoveDestination = destinationUri;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late Directory tempDir;


  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('doujin_lan_server_test_');
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.init();
  });

  tearDown(() async {
    RemoteSourceHeaderRegistry.instance.clear();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('LAN pinning keeps request order and preserves unrelated sources', () async {
    final pinStarted = Completer<void>();
    final finishPin = Completer<void>();
    final unpinStarted = Completer<void>();
    final finishUnpin = Completer<void>();
    var pinRequests = 0;
    var lanClients = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/api/v1/info':
          response.write('{"serverId":"other-pc","allowEdit":true}');
        case '/api/v1/works':
          response.write('{"works":[{"workId":"work","title":"Work"}]}');
        case '/api/v1/works/pin':
          await request.drain<void>();
          if (++pinRequests == 1) {
            pinStarted.complete();
            await finishPin.future;
            response.write('{"pinnedWorkIds":["work"]}');
          } else {
            unpinStarted.complete();
            await finishUnpin.future;
            response.write('{"pinnedWorkIds":[]}');
          }
        default:
          response.statusCode = HttpStatus.noContent;
      }
      await response.close();
    });
    final raw = await SqliteDatabase.open(p.join(tempDir.path, 'local.db'));
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    final sync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: AppDatabase.test(raw)),
    );
    addTearDown(sync.dispose);
    final controller = RemoteLibraryController(
      syncService: sync,
      supportDirectoryProvider: () async => tempDir,
      readSecret: (_) async => null,
      writeSecret: (_, _) async {},
      webDavClientFactory: ({required baseUri, username, password}) =>
          _CatalogWebDav(baseUri: baseUri)..count = 0,
      httpClientFactory: () {
        lanClients++;
        return HttpClient();
      },
    );
    addTearDown(controller.dispose);
    Future<RemoteMediaSource> addDav(String id) => controller.addOrUpdateSource(
      type: RemoteMediaSourceType.webDav,
      name: id,
      baseUrl: 'https://dav.example.test/$id/',
    );
    final first = await addDav('first');
    final lan = await controller.addOrUpdateSource(
      type: RemoteMediaSourceType.windowsLan,
      name: 'Pinned LAN source',
      baseUrl: 'http://127.0.0.1:${server.port}',
    );
    final remaining = await addDav('keep');
    await controller.refreshSource(first.id);
    final work = (await controller.refreshSource(lan.id)).single;
    await controller.refreshSource(remaining.id);

    final pinning = controller.toggleWorksPinned(lan.id, [work.workId]);
    try {
      await pinStarted.future.timeout(const Duration(seconds: 5));
      final clientsBeforeUnpin = lanClients;
      final unpinning = controller.toggleWorksPinned(lan.id, [work.workId]);
      await Future<void>.delayed(Duration.zero);
      expect(lanClients, clientsBeforeUnpin);
      await controller.removeSource(first.id);
      finishPin.complete();
      await pinning;
      expect(controller.worksFor(lan.id).single.isPinned, isTrue);
      await unpinStarted.future.timeout(const Duration(seconds: 5));
      finishUnpin.complete();
      await unpinning;
    } finally {
      if (!finishPin.isCompleted) finishPin.complete();
      if (!finishUnpin.isCompleted) finishUnpin.complete();
    }

    expect(
      controller.sources.map((source) => source.id),
      unorderedEquals([lan.id, remaining.id]),
    );
    expect(controller.worksFor(lan.id).single.isPinned, isFalse);
  });

  test('one WebDAV account cannot be added twice or edited onto another source', () async {
    final sync = CrossPlatformSyncService();
    addTearDown(sync.dispose);
    final secrets = <String, String>{};
    final controller = RemoteLibraryController(
      syncService: sync,
      supportDirectoryProvider: () async => tempDir,
      readSecret: (key) async => secrets[key],
      writeSecret: (key, value) async {
        if (value == null) {
          secrets.remove(key);
        } else {
          secrets[key] = value;
        }
      },
      webDavClientFactory: ({required baseUri, username, password}) =>
          _CatalogWebDav()..count = 0,
    );
    addTearDown(controller.dispose);
    Future<RemoteMediaSource> save(String url, String username, {String? id}) =>
        controller.addOrUpdateSource(
          id: id,
          type: RemoteMediaSourceType.webDav,
          name: 'NAS',
          baseUrl: url,
          username: username,
          secret: url.contains('DAV.EXAMPLE') ? 'original' : 'new',
        );

    final results = await Future.wait([
      save('HTTPS://DAV.EXAMPLE:443/Audio', 'alice'),
      save('https://dav.example/Audio/', ' alice ').then<Object>(
        (source) => source,
        onError: (Object error) => error,
      ),
    ]);
    final alice = results.first as RemoteMediaSource;
    expect(results.last, RemoteMediaSourceConflict.duplicate);
    expect(secrets.values, ['original']);

    final bob = await save('https://dav.example/Audio/', 'bob');
    await expectLater(
      save('https://dav.example/Audio/', 'alice', id: bob.id),
      throwsA(RemoteMediaSourceConflict.duplicate),
    );
    final edited = await save('https://dav.example/Audio/', 'alice', id: alice.id);
    expect(edited.id, alice.id);
    expect(controller.sources.map((source) => source.username), ['alice', 'bob']);
    await Future.wait([controller.refreshSource(alice.id), controller.refreshSource(bob.id)]);
  });

  test('LAN sources reject the same server through another address and reject this PC', () async {
    Future<HttpServer> serve(String id) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path.endsWith('/info')) {
          response.write(jsonEncode({'serverId': id, 'allowSync': true}));
        } else if (request.method == 'HEAD') {
          response.statusCode = HttpStatus.noContent;
        } else {
          response.write('{"works":[]}');
        }
        await response.close();
      });
      return server;
    }

    final remote = await serve('other-pc');
    final alias = await serve('other-pc');
    final local = await serve('this-pc');
    String url(HttpServer server) => 'http://127.0.0.1:${server.port}';
    final sync = CrossPlatformSyncService();
    addTearDown(sync.dispose);
    final controller = RemoteLibraryController(
      syncService: sync,
      supportDirectoryProvider: () async => tempDir,
      localLanServerId: () => 'this-pc',
    );
    addTearDown(controller.dispose);

    Future<RemoteMediaSource> add(HttpServer server, {String? id}) =>
        controller.addOrUpdateSource(
          id: id,
          type: RemoteMediaSourceType.windowsLan,
          name: 'Media PC',
          baseUrl: url(server),
        );

    final saved = await add(remote);
    expect(saved.lanServerId, 'other-pc');
    await expectLater(add(alias), throwsA(RemoteMediaSourceConflict.duplicate));
    await expectLater(add(local), throwsA(RemoteMediaSourceConflict.localServer));
    final edited = await add(alias, id: saved.id);
    expect(edited.baseUrl, url(alias));
    expect(controller.sources.single.id, saved.id);
    expect(RemoteMediaSource.fromJson(edited.toJson()).lanServerId, 'other-pc');
    await controller.refreshSource(saved.id);
  });

  for (final remove in [false, true]) {
    test(
      'a refresh cannot publish a ${remove ? 'removed' : 'replaced'} remote catalog',
      () async {
        final sync = CrossPlatformSyncService();
        addTearDown(sync.dispose);
        final allowOldListing = Completer<void>();
        final oldUri = Uri.parse('https://dav.example.test/old/');
        final newUri = Uri.parse('https://dav.example.test/new/');
        final old = _CatalogWebDav(
          baseUri: oldUri,
          beforeListing: allowOldListing.future,
        )..count = 1;
        final replacement = _CatalogWebDav(baseUri: newUri)..count = 2;
        final controller = RemoteLibraryController(
          syncService: sync,
          supportDirectoryProvider: () async => tempDir,
          readSecret: (_) async => null,
          writeSecret: (_, _) async {},
          webDavClientFactory: ({required baseUri, username, password}) =>
              baseUri == oldUri ? old : replacement,
        );
        addTearDown(controller.dispose);
        Future<RemoteMediaSource> save(Uri uri, {String? id}) =>
            controller.addOrUpdateSource(
              id: id,
              type: RemoteMediaSourceType.webDav,
              name: 'NAS',
              baseUrl: uri.toString(),
            );

        final source = await save(oldUri);
        final first = controller.refreshSource(source.id);
        final sameSource = controller.refreshSource(source.id);
        final cache = File(
          p.join(tempDir.path, 'remote_source_catalogs', '${source.id}.json'),
        );
        try {
          await Future<void>.delayed(Duration.zero);
          expect(old.listings, 1);
          if (remove) {
            await controller.removeSource(source.id);
          } else {
            await save(newUri, id: source.id);
            final fresh = controller.refreshSource(source.id);
            await Future<void>.delayed(Duration.zero);
            expect(replacement.listings, 1);
            expect(await fresh, hasLength(2));
          }
        } finally {
          allowOldListing.complete();
          await Future.wait([first, sameSource]);
        }

        if (remove) {
          expect(controller.hasLoadedCatalog(source.id), isFalse);
          expect(controller.sourceReachability(source.id), isNull);
          expect(await cache.exists(), isFalse);
        } else {
          expect(controller.worksFor(source.id), hasLength(2));
          final cached = await cache.readAsString();
          expect(cached, contains(newUri.toString()));
          expect(cached, isNot(contains(oldUri.toString())));
        }
      },
    );
  }

  test(
    'WebDAV skips GET when a file listing proves unchanged or absent JSON',
    () async {
      String? version = '"v1"';
      final client = _CatalogWebDav(
        workEntries: (uri) async => [
          if (version != null)
            WebDavEntry(
              uri: uri.resolve('doujin-audio.json'),
              name: 'doujin-audio.json',
              isDirectory: false,
              etag: version,
            ),
        ],
      )
        ..count = 1
        ..folderName = 'Album'
        ..sidecarEtag = version;
      addTearDown(client.close);
      final source = RemoteMediaSource(
        id: 'dav',
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
        createdAtMs: 0,
      );
      final sidecars = <String, WebDavSidecar>{};
      Future<String> refresh() async =>
          (await const WebDavMediaSourceAdapter().fetchWorks(
            source: source,
            client: client,
            sidecars: sidecars,
          )).single.title;
      expect(await refresh(), 'Saved title');
      expect(await refresh(), 'Saved title');
      version = null;
      expect(await refresh(), 'Album');
      expect(sidecars, isEmpty);
      expect(client.sidecarReads, 1);
    },
  );

  test(
    'WebDAV validates the JSON file independently of its directory and notices deletion',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final validators = <String?>[];
      var version = 1;
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        if (request.method == 'PROPFIND') {
          response.statusCode = HttpStatus.multiStatus;
          response.write(
            '<d:multistatus xmlns:d="DAV:"><d:response>'
            '<d:href>/RJ100000/</d:href><d:propstat><d:prop>'
            '<d:getetag>"directory"</d:getetag>'
            '<d:resourcetype><d:collection/></d:resourcetype>'
            '</d:prop></d:propstat></d:response></d:multistatus>',
          );
        } else {
          expect(request.uri.path, '/RJ100000/doujin-audio.json');
          final validator = request.headers.value(HttpHeaders.ifNoneMatchHeader);
          validators.add(validator);
          final etag = '"v$version"';
          if (version == 0) {
            response.statusCode = HttpStatus.notFound;
          } else if (validator == etag) {
            response.statusCode = HttpStatus.notModified;
          } else {
            response.headers.set(HttpHeaders.etagHeader, etag);
            response.write(
              jsonEncode({
                'schemaVersion': 1,
                'type': 'audio-detail',
                'workTitle': 'Title $version',
              }),
            );
          }
        }
        await response.close();
      });
      final sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
      final controller = RemoteLibraryController(
        syncService: sync,
        supportDirectoryProvider: () async => tempDir,
        readSecret: (_) async => null,
        writeSecret: (_, _) async {},
      );
      addTearDown(controller.dispose);
      final source = await controller.addOrUpdateSource(
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: 'http://127.0.0.1:${server.port}/',
      );
      Future<String> refresh() async =>
          (await controller.refreshSource(source.id)).single.title;
      expect(await refresh(), 'Title 1');
      await controller.addOrUpdateSource(
        id: source.id,
        type: source.type,
        name: 'Renamed source',
        baseUrl: source.baseUrl,
      );
      expect(controller.isLoading(source.id), isFalse);
      expect(await refresh(), 'Title 1');
      version = 2;
      expect(await refresh(), 'Title 2');
      version = 0;
      expect(await refresh(), 'RJ100000');
      version = 3;
      expect(await refresh(), 'Title 3');
      expect(validators, [null, '"v1"', '"v1"', '"v2"', null]);
    },
  );

  test(
    'large WebDAV previews stay ordered and cancellation stops hydration',
    () async {
      final client = _CatalogWebDav()..count = 600;
      addTearDown(client.close);
      final source = RemoteMediaSource(
        id: 'dav',
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
        createdAtMs: 0,
      );
      var active = true;
      final result = await const WebDavMediaSourceAdapter().fetchWorks(
        source: source,
        client: client,
        isActive: () => active,
        onDirectory: (directory) {
          expect(directory.map((work) => work.title), [
            for (var i = 100000; i < 100600; i++) 'RJ$i',
          ]);
          active = false;
        },
      );
      expect(active, isFalse);
      expect(result, isEmpty);
      expect(client.sidecarReads, 0);
    },
  );

  test(
    'WebDAV publishes the work directory while sidecars are pending',
    () async {
      final releaseDetails = Completer<void>();
      final directory = Completer<List<RemoteLibraryWork>>();
      final client = _CatalogWebDav(beforeSidecar: releaseDetails.future)..count = 2;
      addTearDown(client.close);
      final source = RemoteMediaSource(
        id: 'dav',
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
        createdAtMs: 0,
      );
      final result = const WebDavMediaSourceAdapter().fetchWorks(
        source: source,
        client: client,
        onDirectory: directory.complete,
      );
      try {
        final first = await directory.future.timeout(const Duration(seconds: 2));
        expect(first.map((work) => work.title), ['RJ100000', 'RJ100001']);
      } finally {
        releaseDetails.complete();
      }
      final finished = await result;
      expect(finished.map((work) => work.title), everyElement('Saved title'));
    },
  );

  test(
    'WebDAV browses one folder and shares requests with full work loads',
    () async {
      final base = Uri.parse('https://dav.example.test/audio/');
      final root = base.resolve('RJ100000/');
      final childPath = root.resolve('Bonus%20disc/');
      final releaseChild = Completer<void>();
      final childStarted = Completer<void>();
      final requests = <Uri, int>{};
      final sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
      final client = _CatalogWebDav(
        baseUri: base,
        workEntries: (uri) async {
          requests.update(uri, (count) => count + 1, ifAbsent: () => 1);
          if (uri == root) {
            return [
              WebDavEntry(
                uri: childPath,
                name: 'Bonus disc',
                isDirectory: true,
              ),
              WebDavEntry(
                uri: root.resolve('01.mp3'),
                name: '01.mp3',
                isDirectory: false,
              ),
            ];
          }
          expect(uri, childPath);
          if (!childStarted.isCompleted) childStarted.complete();
          await releaseChild.future;
          return [
            WebDavEntry(
              uri: uri.resolve('02.mp3'),
              name: '02.mp3',
              isDirectory: false,
            ),
            WebDavEntry(
              uri: uri.resolve('02.srt'),
              name: '02.srt',
              isDirectory: false,
            ),
          ];
        },
      );
      final controller = RemoteLibraryController(
        syncService: sync,
        supportDirectoryProvider: () async => tempDir,
        readSecret: (_) async => null,
        writeSecret: (_, _) async {},
        webDavClientFactory: ({required baseUri, username, password}) => client,
      );
      addTearDown(controller.dispose);
      final source = await controller.addOrUpdateSource(
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: base.toString(),
      );
      final work = RemoteLibraryWork(
        sourceId: source.id,
        workId: 'work',
        rjCode: 'RJ100000',
        title: 'Work',
        circleName: '',
        directoryUri: root.toString(),
      );

      final first = await controller.loadWebDavWorkDirectory(work, '');
      expect(first.map((entry) => entry.title), ['Bonus disc', '01.mp3']);
      expect(first.first.children, isEmpty);
      expect(requests, {root: 1});
      expect(controller.cachedTreeFor(work), isNull);

      final child = controller.loadWebDavWorkDirectory(work, 'Bonus disc');
      final whole = controller.ensureWorkTree(work);
      final secondWhole = controller.ensureWorkTree(work);
      try {
        await childStarted.future.timeout(const Duration(seconds: 2));
        expect(requests, {root: 1, childPath: 1});
        expect(controller.cachedWebDavDirectory(work, ''), same(first));
      } finally {
        releaseChild.complete();
      }
      final files = await child;
      final tree = await whole;
      expect(await secondWhole, same(tree));
      expect(files.map((entry) => entry.relativePath), [
        'Bonus disc/02.mp3',
        'Bonus disc/02.srt',
      ]);
      expect(tree.first.children, files);
      expect(requests, {root: 1, childPath: 1});
    },
  );

  test(
    'WebDAV keeps metadata and first index times across refresh and errors',
    () async {
      final client = _CatalogWebDav();
      addTearDown(client.close);
      final source = RemoteMediaSource(
        id: 'dav',
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
        createdAtMs: 0,
      );
      const adapter = WebDavMediaSourceAdapter();
      final before = await adapter.fetchWorks(
        source: source,
        client: client,
        indexedAtMs: 100,
      );
      expect(before, hasLength(120));
      expect(before.map((work) => work.addedAtMs), everyElement(100));
      client.count++;
      final after = await adapter.fetchWorks(
        source: source,
        client: client,
        cachedWorks: before.map(
          (work) => RemoteLibraryWork.fromJson(work.toJson()),
        ),
        indexedAtMs: 200,
      );
      expect(after, hasLength(121));
      expect(
        after.where((work) => work.rjCode != 'RJ100120').map((work) => work.addedAtMs),
        everyElement(100),
      );
      expect(
        after.singleWhere((work) => work.rjCode == 'RJ100120').addedAtMs,
        200,
      );
      expect(
        after.every(
          (work) =>
              work.title == 'Saved title' && work.tags.contains('Saved tag'),
        ),
        isTrue,
      );
      client.failSidecarRead = true;
      final stale = await adapter.fetchWorks(
        source: source,
        client: client,
        cachedWorks: after,
        indexedAtMs: 300,
      );
      expect(stale.map((work) => work.title), everyElement('Saved title'));
      expect(stale.map((work) => work.addedAtMs).toSet(), {100, 200});
    },
  );

  test(
    'WebDAV work tree discovery preserves a pinned review and timestamps',
    () async {
      final sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
      final client = _CatalogWebDav()
        ..count = 1
        ..sidecar = jsonEncode({
          'schemaVersion': 1,
          'type': 'audio-detail',
          'workTitle': 'Edited title',
          'reviewText': 'Saved review',
          'userRating': 5,
          'reviewUpdatedAt': '2026-11-23T00:00:00.000Z',
          'updatedAt': '2026-11-24T00:00:00.000Z',
        });
      final controller = RemoteLibraryController(
        syncService: sync,
        supportDirectoryProvider: () async => tempDir,
        readSecret: (_) async => null,
        writeSecret: (_, _) async {},
        webDavClientFactory: ({required baseUri, username, password}) => client,
      );
      addTearDown(controller.dispose);
      final saved = await controller.addOrUpdateSource(
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
      );
      final work = (await controller.refreshSource(saved.id)).single;
      expect(work.reviewText, 'Saved review');
      expect(work.hasSubtitle, isFalse);
      expect(work.coverUrl, isNull);

      await controller.toggleWorksPinned(saved.id, [work.workId]);
      final tree = await controller.ensureWorkTree(work);
      expect(tree.map((entry) => entry.title), contains('track.srt'));

      final latest = controller.worksFor(saved.id).single;
      expect(latest.title, 'Edited title');
      expect(latest.reviewText, work.reviewText);
      expect(latest.reviewUpdatedAtMs, work.reviewUpdatedAtMs);
      expect(latest.detailUpdatedAtMs, work.detailUpdatedAtMs);
      expect(latest.isPinned, isTrue);
      expect(latest.hasSubtitle, isTrue);
      expect(latest.coverUrl, endsWith('/cover.png'));

      client.sidecar = client.sidecar.replaceFirst('Edited title', 'New title');
      final refreshed = (await controller.refreshSource(saved.id)).single;
      expect(refreshed.title, 'New title');
      expect(refreshed.reviewText, 'Saved review');
      expect(refreshed.isPinned, isTrue);
      expect(refreshed.hasSubtitle, isTrue);
    },
  );

  test(
    'WebDAV sidecar hydration merges pinning and discoveries made during refresh',
    () async {
      final sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
      final release = Completer<void>();
      final client = _CatalogWebDav(beforeSidecar: release.future)
        ..count = 1
        ..sidecar = jsonEncode({
          'schemaVersion': 1,
          'type': 'audio-detail',
          'workTitle': 'Hydrated title',
          'reviewText': 'Hydrated review',
          'reviewUpdatedAt': '2026-11-24T00:00:00.000Z',
        });
      final controller = RemoteLibraryController(
        syncService: sync,
        supportDirectoryProvider: () async => tempDir,
        readSecret: (_) async => null,
        writeSecret: (_, _) async {},
        webDavClientFactory: ({required baseUri, username, password}) => client,
      );
      addTearDown(controller.dispose);
      final saved = await controller.addOrUpdateSource(
        type: RemoteMediaSourceType.webDav,
        name: 'NAS',
        baseUrl: client.baseUri.toString(),
      );
      final provisional = Completer<RemoteLibraryWork>();
      void completeWhenVisible() {
        final works = controller.worksFor(saved.id);
        if (works.isNotEmpty && !provisional.isCompleted) {
          provisional.complete(works.single);
        }
      }

      controller.addListener(completeWhenVisible);
      final hydration = controller.refreshSource(saved.id);
      try {
        completeWhenVisible();
        final work = await provisional.future.timeout(
          const Duration(seconds: 2),
        );
        expect(work.title, 'RJ100000');
        await controller.toggleWorksPinned(saved.id, [work.workId]);
        await controller.ensureWorkTree(work);
      } finally {
        controller.removeListener(completeWhenVisible);
        release.complete();
      }

      final work = (await hydration).single;
      final missing = MusicTrack(
        path: '/gone/01.mp3',
        displayName: '01',
        groupKey: '/gone',
        groupTitle: 'Gone',
        groupSubtitle: '',
        isSingle: false,
      );
      expect(controller.resolveHistoryWork(missing, 'RJ100000'), same(work));
      expect(controller.resolveHistoryWork(missing, 'RJ100001'), isNull);
      expect(work.title, 'Hydrated title');
      expect(work.reviewText, 'Hydrated review');
      expect(work.isPinned, isTrue);
      expect(work.hasSubtitle, isTrue);
      expect(work.coverUrl, endsWith('/cover.png'));
    },
  );

  test(
    'WebDAV rejects a work tree that finishes after its source changes',
    () async {
      final sync = CrossPlatformSyncService();
      addTearDown(sync.dispose);
      final oldUri = Uri.parse('https://dav.example.test/old/');
      final newUri = Uri.parse('https://dav.example.test/new/');
      final entered = Completer<void>();
      final release = Completer<void>();
      final old = _CatalogWebDav(
        baseUri: oldUri,
        beforeWorkTree: () {
          entered.complete();
          return release.future;
        },
      )..count = 1;
      final replacement = _CatalogWebDav(baseUri: newUri)..count = 1;
      final controller = RemoteLibraryController(
        syncService: sync,
        supportDirectoryProvider: () async => tempDir,
        readSecret: (_) async => null,
        writeSecret: (_, _) async {},
        webDavClientFactory: ({required baseUri, username, password}) =>
            baseUri == oldUri ? old : replacement,
      );
      addTearDown(controller.dispose);
      Future<RemoteMediaSource> save(Uri uri, {String? id}) =>
          controller.addOrUpdateSource(
            id: id,
            type: RemoteMediaSourceType.webDav,
            name: 'NAS',
            baseUrl: uri.toString(),
          );
      final source = await save(oldUri);
      final work = (await controller.refreshSource(source.id)).single;
      final load = expectLater(
        controller.ensureWorkTree(work),
        throwsA(isA<StateError>()),
      );
      try {
        await entered.future;
        await save(newUri, id: source.id);
        await controller.refreshSource(source.id);
      } finally {
        release.complete();
      }
      await load;
      expect(controller.cachedTreeFor(work), isNull);
      expect(controller.worksFor(source.id).single.hasSubtitle, isFalse);
    },
  );

  test(
    'WebDAV rejects incompatible sidecar before modifying metadata or moving a folder',
    () async {
      final client = _CatalogWebDav()
        ..sidecar =
            '[{"targetPath":"01.flac","timeSegmentLabels":[{"label":"keep"}]}]';
      addTearDown(client.close);
      final work = RemoteLibraryWork(
        sourceId: 'dav',
        workId: 'one',
        rjCode: 'RJ100000',
        title: 'Work',
        folderName: 'RJ100000',
        circleName: '',
        directoryUri: client.baseUri.resolve('RJ100000/').toString(),
      );
      const adapter = WebDavMediaSourceAdapter();
      await expectLater(
        adapter.saveWorkReview(
          work: work,
          client: client,
          listenStatus: null,
          userRating: 4,
          reviewText: 'review',
        ),
        throwsFormatException,
      );
      await expectLater(
        adapter.saveWorkDetail(
          work: work,
          client: client,
          metadata: DlsiteMetadata(
            rjCode: work.rjCode,
            workTitle: work.title,
            circleName: '',
            voiceActors: [],
            tags: [],
          ),
          newFolderName: 'Renamed',
        ),
        throwsFormatException,
      );
      expect(client.writes, 0);
      expect(client.moves, 0);
    },
  );

  test('WebDAV restores non-RJ progress and markers across device-local source IDs', () async {
    final raw = await SqliteDatabase.open(p.join(tempDir.path, 'identity.db'));
    addTearDown(raw.close);
    await AppDatabase.createSchemaForTest(raw);
    final db = AppDatabase.test(raw);
    final sync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: db),
    );
    addTearDown(sync.dispose);
    final client = _CatalogWebDav()
      ..count = 1
      ..folderName = 'Bedtime';
    final controller = RemoteLibraryController(
      syncService: sync,
      supportDirectoryProvider: () async => tempDir,
      readSecret: (_) async => null,
      writeSecret: (_, _) async {},
      webDavClientFactory: ({required baseUri, username, password}) => client,
    );
    addTearDown(controller.dispose);
    Future<RemoteLibraryWork> add(String id, String account) async {
      final source = await controller.addOrUpdateSource(
        id: id, type: RemoteMediaSourceType.webDav, name: id,
        baseUrl: client.baseUri.toString(), username: account,
      );
      return (await controller.refreshSource(source.id)).single;
    }

    final first = await add('phone', 'alice');
    final legacy = 'asmr-key:${first.uniqueKey}';
    await db.saveRemoteTrackProgress(
      workKey: legacy, relativePath: 'track.mp3', positionMs: 3000, playedAtMs: 4500,
    );
    await db.upsertTimeSegmentLabel(TimeSegmentLabelRecord(
      id: 'old', trackKey: '$legacy::track.mp3', name: 'A',
      startMs: 200, endMs: 900, colorValue: 123, createdAtMs: 1, updatedAtMs: 2,
    ));
    expect((await controller.loadLatestPlaybackTimes([first]))[first.uniqueKey], 4500);
    final old = (await controller.loadPlayableTracks(first)).single;
    expect(old.lastPlayedPosition.inMilliseconds, 3000);
    final key = TimeSegmentLabel.trackKeyFor(old);
    expect(key, isNot(contains('phone')));
    expect(key, isNot(contains('alice')));
    expect((await db.loadTimeSegmentLabels(key)).single.id, 'old');
    await sync.saveRemoteTrackProgress(old, position: const Duration(seconds: 5),
      playedAt: DateTime.fromMillisecondsSinceEpoch(9000));
    await controller.removeSource(first.sourceId);
    final second = await add('desktop', 'alice');
    final remote = (await controller.loadPlayableTracks(second)).single;
    expect(remote.lastPlayedPosition.inMilliseconds, 5000);
    expect(TimeSegmentLabel.trackKeyFor(remote), key);
    expect(controller.resolveWorkForTrack(remote)?.uniqueKey, second.uniqueKey);
    expect((await controller.loadLatestPlaybackTimes([second]))[second.uniqueKey], 9000);
    final other = await add('other', 'bob');
    final unrelated = (await controller.loadPlayableTracks(other)).single;
    expect(unrelated.lastPlayedPosition, Duration.zero);
    expect(TimeSegmentLabel.trackKeyFor(unrelated), isNot(key));
  });

  test(
    'WebDAV renames retarget covers, clear duration and undo failed writes',
    () async {
      final client = _CatalogWebDav()
        ..sidecarEtag = '"v1"'
        ..sidecar = jsonEncode({
          'schemaVersion': 1,
          'type': 'audio-detail',
          'cardCoverPath': 'Disc/one.png',
          'cardCoverSelected': true,
          'durationMs': 3600,
        });
      addTearDown(client.close);
      final dir = client.baseUri.resolve('Work/');
      final work = RemoteLibraryWork(
        sourceId: 'dav',
        workId: 'one',
        rjCode: 'RJ100000',
        title: 'Work',
        folderName: 'Work',
        circleName: '',
        durationMs: 3600,
        directoryUri: dir.toString(),
        coverUrl: dir.resolve('Disc/one.png').toString(),
      );
      const adapter = WebDavMediaSourceAdapter();
      final metadata = DlsiteMetadata(
        rjCode: work.rjCode,
        workTitle: work.title,
        circleName: '',
        voiceActors: [],
        tags: [],
      );
      await expectLater(
        adapter.saveWorkDetail(
          work: work,
          client: client,
          metadata: metadata,
          newFolderName: 'NeverMoved',
          coverBytes: Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]),
        ),
        throwsFormatException,
      );
      expect(client.moves, 0);
      expect(client.writes, 0);
      final moved = await adapter.renameWorkEntry(
        work: work,
        client: client,
        relativePath: 'Disc',
        newName: 'Art',
        isDirectory: true,
      );
      expect(moved.coverUrl, endsWith('/Work/Art/one.png'));
      expect(jsonDecode(client.sidecar)['cardCoverPath'], 'Art/one.png');
      expect(client.lastEtag, '"v1"');
      final edited = await adapter.saveWorkDetail(
        work: moved,
        client: client,
        metadata: metadata,
        newFolderName: 'New',
      );
      expect(edited.durationMs, 0);
      expect(edited.coverUrl, endsWith('/New/Art/one.png'));
      client.failWrite = true;
      await expectLater(
        adapter.saveWorkDetail(
          work: edited,
          client: client,
          metadata: metadata,
          newFolderName: 'Fail',
        ),
        throwsA(isA<WebDavException>()),
      );
      expect(client.lastMoveDestination.toString(), edited.directoryUri);
    },
  );

  test('WebDAV file rename preserves the original extension', () async {
    final client = _CatalogWebDav();
    addTearDown(client.close);
    final work = RemoteLibraryWork(
      sourceId: 'dav',
      workId: 'one',
      rjCode: 'RJ100000',
      title: 'Work',
      folderName: 'Work',
      circleName: '',
      directoryUri: client.baseUri.resolve('Work/').toString(),
    );
    for (final name in ['Opening', 'Opening.flac']) {
      await const WebDavMediaSourceAdapter().renameWorkEntry(
        work: work,
        client: client,
        relativePath: 'Disc/01.flac',
        newName: name,
        isDirectory: false,
      );
      expect(client.lastMoveDestination?.path, '/audio/Work/Disc/Opening.flac');
    }
  });

  test('Android SAF library streams ranges and resolves remote-only collections while connected', () async {
    const libraryUri = 'content://test/tree/primary%3AVoice/document/primary%3AVoice';
    const root = '$libraryUri%2FWork';
    const workRoot = '$libraryUri::Work';
    const media = '$root%2FDisc%2F01.mp3';
    const lyrics = '$root%2FDisc%2F01.lrc';
    const channel = MethodChannel('test/lan-saf');
    final savedImage = File(p.join(tempDir.path, 'saved-cover.png'));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final closed = Completer<void>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == FileCacheMethod.closeLanDocument) closed.complete();
      calls.add(call);
      final value = switch (call.method) {
        FileCacheMethod.writeFileBytesToFolder => {
          'path': (await savedImage.writeAsBytes(call.arguments['bytes'] as Uint8List)).path,
          'sourcePath': '$root%2Fcover.png',
        },
        FileCacheMethod.openLanDocument => {'id': 9, 'length': 10},
        FileCacheMethod.readLanDocument => Uint8List.fromList([3, 4, 5]),
        FileCacheMethod.closeLanDocument => true,
        _ => throw StateError(call.method),
      };
      return {'ok': true, 'value': value};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final db = await SqliteDatabase.open(p.join(tempDir.path, 'saf.db'));
    addTearDown(db.close);
    await AppDatabase.createSchemaForTest(db);
    final database = AppDatabase.test(db);
    final track = MusicTrack(
      path: media, displayName: '01', groupKey: '$root%2FDisc', groupTitle: 'Disc',
      groupSubtitle: '', isSingle: false, lyricsPath: lyrics, fileSizeBytes: 10,
    );
    final service = LibraryService();
    service.watchedLibraries.add(libraryUri);
    service.library.add(track);
    service.library.add(MusicTrack(
      path: '$root%2FBonus%2F02.mp3', displayName: '02',
      groupKey: '$root%2FBonus', groupTitle: 'Bonus',
      groupSubtitle: '', isSingle: false,
    ));
    service.groupOrder.addAll([track.groupKey, '$root%2FBonus']);
    service.rebuildLibraryIndexes();
    final library = LibraryFacade.create(
      databaseRepository: SqliteLibraryRepository(database: database),
      jsonDocumentStore: DefaultJsonDocumentStore(), service: service,
    );
    library.configureCoverArtworkRuntime(
      isActiveCoverKey: (_) => false,
      onActiveCoverChanged: () {},
    );
    addTearDown(library.dispose);
    final sync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: database),
    );
    addTearDown(sync.dispose);
    final cover = await File(p.join(tempDir.path, 'root-cover.jpg'))
        .writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
    expect(await library.setFolderManualCover(workRoot, cover.path, newlySaved: true), isNotNull);
    final local = CollectionWork.local(
      AudioDetailTarget.libraryRootFolder(workRoot), title: 'Work',
    );
    final hostStore = TestCollectionStore();
    addTearDown(hostStore.dispose);
    final host = CollectionController(hostStore, catalog: () => [local]);
    addTearDown(host.dispose);
    final group = await host.saveGroup('LAN');
    await host.setMembership([local], {group: true});
    final server = LanMediaServerService(
      library: library, syncService: sync, collectionStore: hostStore,
      documents: FileCachePlatformGateway(channel: channel, isAndroid: () => true),
      enableDiscovery: false, bindAddress: InternetAddress.loopbackIPv4,
      allowNonWindowsForTest: true, readSecret: (_) async => '123456',
      writeSecret: (_, _) async {},
    );
    addTearDown(() async {
      await server.stopForShutdown(fastShutdown: true);
      server.dispose();
    });
    await server.updateSettings(const LanServerSettings(
      enabled: true, allowRemoteEdit: false, allowSync: true, port: 0,
    ));
    final port = server.boundPort!;
    var now = DateTime.now();
    final client = RemoteLibraryController(
      syncService: sync, clock: () => now,
      supportDirectoryProvider: () async => tempDir,
      readSecret: (_) async => null, writeSecret: (_, _) async {},
    );
    addTearDown(client.dispose);
    final source = await client.addOrUpdateSource(
      name: 'Phone', type: RemoteMediaSourceType.windowsLan,
      baseUrl: 'http://127.0.0.1:$port', secret: '123456',
    );
    expect(source.allowEdit, isFalse);
    final work = (await client.refreshSource(source.id)).single;
    expect(work.collectionId, host.identity(local));
    final tracks = await client.loadPlayableTracks(work);
    expect(work.folderName, 'Work');
    expect(work.title, 'Work');
    expect(work.trackCount, 2);
    expect(tracks.map((t) => t.remoteMetadata!['trackRelativePath']),
        unorderedEquals(['Disc/01.mp3', 'Bonus/02.mp3']));
    final disc = tracks.singleWhere((t) => t.remoteMetadata!['trackRelativePath'] == 'Disc/01.mp3');
    final localIdentity = CrossPlatformMediaIdentity.fromTrack(track)!;
    expect(localIdentity.syncKey, 'work:work::disc/01.mp3');
    expect(CrossPlatformMediaIdentity.fromTrack(disc)!.syncKey, localIdentity.syncKey);
    expect(TimeSegmentLabel.trackKeyFor(disc), localIdentity.timeSegmentTrackKey);
    expect(disc.remoteMetadata!['subtitleUrl'], isNotNull);
    expect(disc.path, isNot(contains('content:')));
    final http = HttpClient();
    addTearDown(() => http.close(force: true));
    final artwork = await http.getUrl(Uri.parse('http://127.0.0.1:$port/api/v1/covers/${work.workId}'));
    artwork.headers.set(HttpHeaders.authorizationHeader, 'Bearer 123456');
    final image = await artwork.close();
    expect(image.statusCode, HttpStatus.ok);
    expect(await image.expand((chunk) => chunk).toList(), await cover.readAsBytes());
    final req = await http.getUrl(Uri.parse(
      (disc.remoteMetadata!['playbackUrls'] as List).single as String,
    ));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer 123456');
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=3-5');
    final response = await req.close();
    expect(response.statusCode, HttpStatus.partialContent);
    expect(await response.expand((chunk) => chunk).toList(), [3, 4, 5]);
    expect(calls.first.arguments, {'path': media});
    expect(calls[1].arguments, {'id': 9, 'skip': 3, 'count': 3});
    await closed.future.timeout(const Duration(seconds: 3));
    expect(calls.last.method, FileCacheMethod.closeLanDocument);

    Future<int> mutate(String method, String route, Map<String, Object> body) async {
      final request = await http.openUrl(
        method, Uri.parse('http://127.0.0.1:$port/api/v1/works/$route'),
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer 123456');
      request.write(jsonEncode(body));
      final result = await request.close();
      await result.drain<void>();
      return result.statusCode;
    }

    final id = work.workId;
    Future<int> edit() => mutate('PUT', '$id/detail', {'title': 'Blocked'});
    expect(LanServerSettings.fromJson({}).allowRemoteMetadataEdit, isFalse);
    expect(source.canEditMetadata, isFalse);
    expect(await edit(), HttpStatus.forbidden);
    await server.updateSettings(server.settings.copyWith(allowRemoteMetadataEdit: true));
    expect(LanServerSettings.fromJson(server.settings.toJson()).allowRemoteMetadataEdit, isTrue);
    await client.refreshSource(source.id);
    expect(client.sourceById(source.id)!.canEditMetadata, isTrue);
    expect(client.sourceById(source.id)!.allowEdit, isFalse);
    expect(await mutate('PUT', '$id/detail', {
      'title': 'Blocked', 'newFolderName': 'Renamed',
    }), HttpStatus.forbidden);
    expect(await mutate('PUT', '$id/review', {}), HttpStatus.forbidden);
    expect(await mutate('POST', '$id/entry-rename', {}), HttpStatus.forbidden);
    expect(await mutate('POST', '$id/cover', {}), HttpStatus.forbidden);
    expect(await mutate('POST', 'remove', {'workIds': [id]}), HttpStatus.forbidden);
    expect(await mutate('PUT', '$id/detail', {
      'coverBytesBase64': base64Encode([1, 2, 3]),
    }), HttpStatus.badRequest);
    expect((await client.refreshSource(source.id)).single.title, 'Work');
    expect(await savedImage.exists(), isFalse);

    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final images = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => images.close(force: true));
    images.listen((request) async {
      request.response.add(
        request.uri.path == '/broken' ? utf8.encode('<html>error</html>') : png,
      );
      await request.response.close();
    });
    await expectLater(
      client.saveWorkDetail(
        work,
        metadata: DlsiteMetadata(
          rjCode: 'RJ123456',
          workTitle: 'Must not save',
          circleName: '',
          tags: [],
          voiceActors: [],
          coverUrl: 'http://127.0.0.1:${images.port}/broken',
        ),
        saveCover: true,
      ),
      throwsA(isA<HttpException>()),
    );
    expect(await savedImage.exists(), isFalse);
    final updated = await client.saveWorkDetail(
      work,
      metadata: DlsiteMetadata(
        rjCode: 'RJ123456', workTitle: 'Updated', circleName: 'Circle',
        tags: ['Tag'], voiceActors: ['CV'],
        coverUrl: 'http://127.0.0.1:${images.port}/image.jpg',
      ),
      saveCover: true,
      preserveDuration: true,
    );
    expect(updated.title, 'Updated');
    final write = calls.singleWhere((call) => call.method == FileCacheMethod.writeFileBytesToFolder);
    expect(write.arguments['folder'], workRoot);
    expect(write.arguments['name'], 'cover.png');
    expect(write.arguments['mimeType'], 'image/png');
    expect(await savedImage.readAsBytes(), png);
    expect(updated.coverUrl, isNot(work.coverUrl));
    final newArtwork = await http.getUrl(Uri.parse(updated.coverUrl!));
    newArtwork.headers.set(HttpHeaders.authorizationHeader, 'Bearer 123456');
    final newImage = await newArtwork.close();
    expect(newImage.statusCode, HttpStatus.ok);
    expect(await newImage.expand((chunk) => chunk).toList(), png);
    await server.updateSettings(server.settings.copyWith(allowRemoteMetadataEdit: false));
    expect(await edit(), HttpStatus.forbidden);
    final refreshed = (await client.refreshSource(source.id)).single;
    expect(client.sourceById(source.id)!.canEditMetadata, isFalse);
    expect(refreshed.title, 'Updated');
    expect(refreshed.tags, ['Tag']);
    expect(refreshed.voiceActors, ['CV']);
    expect(refreshed.folderName, 'Work');
    final peerStore = TestCollectionStore();
    addTearDown(peerStore.dispose);
    await peerStore.write(hostStore.rows.values.where((r) => r.kind != 'binding').toList(), []);
    final catalog = <CollectionWork>[];
    final peer = CollectionController(peerStore, catalog: () => catalog,
      connectedWorks: () => client.connectedLanWorks);
    addTearDown(peer.dispose);
    await peer.settled;
    CollectionWork member() => peer.group(group)!.items.single.work;
    expect(member().lan?.workId, work.workId);
    expect(member().target, isNull);
    expect(member().toItem().toString(), isNot(contains('127.0.0.1')));
    await server.updateSettings(server.settings.copyWith(enabled: false));
    now = now.add(const Duration(seconds: 10));
    await client.checkLanCatalogs();
    peer.retry();
    await peer.settled;
    expect(member().available, isFalse);
    expect(client.worksFor(source.id), isNotEmpty);
    await server.updateSettings(server.settings.copyWith(enabled: true, port: port));
    await client.checkLanCatalogs();
    peer.retry();
    await peer.settled;
    expect(member().lan?.workId, work.workId);
    expect(peerStore.rows.values.any((r) => r.kind == 'binding'), isFalse);
  });

  test('LanMediaServerService enforces PIN auth, Range slicing, path sandbox, and 1-click LAN sync', () async {
    // 1. Prepare Windows server library root, work folder, excluded folder, and outside file.
    final libraryRoot = await Directory(p.join(tempDir.path, 'VoiceLib')).create();
    final workDir = await Directory(
      p.join(libraryRoot.path, '[SnowCircle] RJ654321 Bedtime Ear Cleaning'),
    ).create();
    final excludedSubDir = await Directory(p.join(workDir.path, 'ExcludedBonus')).create();
    final outsideFile = File(p.join(tempDir.path, 'outside_secret.txt'));
    await outsideFile.writeAsString('TOP_SECRET');

    final audioBytes = Uint8List.fromList(
      List<int>.generate(64, (index) => index + 10),
    );
    final trackFile = File(p.join(workDir.path, '01_ear_cleaning.mp3'));
    await trackFile.writeAsBytes(audioBytes);
    final videoFile = File(p.join(workDir.path, '02_preview.mp4'));
    await videoFile.writeAsBytes(<int>[0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70]);
    await File(p.join(workDir.path, '01_ear_cleaning.lrc')).writeAsString(
      '[00:01.00] Good evening',
    );
    await File(p.join(workDir.path, 'tracklist.txt')).writeAsString('Track 01');
    final notesFiles = [
      for (var number = 39; number >= 0; number--)
        'notes-$number.txt',
    ];
    await Future.wait([
      for (final name in notesFiles)
        File(p.join(workDir.path, name)).writeAsString('Notes'),
    ]);
    await File(p.join(workDir.path, 'cover.jpg')).writeAsBytes(<int>[0xFF, 0xD8, 0xFF, 0xD9]);
    final excludedFile = File(p.join(excludedSubDir.path, 'secret_bonus.mp3'));
    await excludedFile.writeAsBytes(<int>[1, 2, 3]);

    final serverRawDb = await SqliteDatabase.open(
      p.join(tempDir.path, 'server.db'),
    );
    final clientRawDb = await SqliteDatabase.open(
      p.join(tempDir.path, 'client.db'),
    );
    addTearDown(() async {
      await serverRawDb.close();
      await clientRawDb.close();
    });
    await AppDatabase.createSchemaForTest(serverRawDb);
    await AppDatabase.createSchemaForTest(clientRawDb);
    final serverDb = AppDatabase.test(serverRawDb);
    final clientDb = AppDatabase.test(clientRawDb);

    final serverTrack = MusicTrack(
      path: trackFile.path,
      displayName: '01_ear_cleaning.mp3',
      groupKey: workDir.path,
      groupTitle: '[SnowCircle] RJ654321 Bedtime Ear Cleaning',
      groupSubtitle: workDir.path,
      isSingle: false,
      duration: const Duration(minutes: 25),
      scannedAt: DateTime.fromMillisecondsSinceEpoch(100000),
      lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(200000),
      lyricsPath: p.join(workDir.path, '01_ear_cleaning.lrc'),
    );
    final libraryService = _CountingLibraryService();
    libraryService.watchedLibraries.add(libraryRoot.path);
    libraryService.excludedLibraryFolders[libraryRoot.path] =
        LibraryService.createPathSet(<String>[excludedSubDir.path]);
    libraryService.library.add(serverTrack);
    libraryService.groupOrder.add(workDir.path);
    libraryService.rebuildLibraryIndexes();

    final libraryRepo = SqliteLibraryRepository(database: serverDb);
    await libraryRepo.saveAllTracks(<MusicTrack>[serverTrack]);

    final libraryFacade = LibraryFacade.create(
      databaseRepository: libraryRepo,
      jsonDocumentStore: DefaultJsonDocumentStore(),
      service: libraryService,
    );
    libraryFacade.configureCoverArtworkRuntime(
      isActiveCoverKey: (_) => false,
      onActiveCoverChanged: () {},
    );
    addTearDown(libraryFacade.dispose);

    await libraryFacade.saveAudioDetail(
      AudioDetail(
        target: AudioDetailTarget.libraryRootFolder(workDir.path),
        rjCode: 'RJ654321',
        workTitle: 'Bedtime Ear Cleaning',
        circleName: 'SnowCircle',
        voiceActors: const <String>['CV-A'],
        tags: const <String>['耳かき'],
      ),
    );

    // Server has 20 min of listening time; Android client has 15 min + 9 min playback position.
    await serverDb.importListeningBatch('srv-1', const <ListeningDayRecord>[
      ListeningDayRecord(date: '2026-11-24', totalMs: 1200000, works: []),
    ]);
    await clientDb.importListeningBatch('cli-1', const <ListeningDayRecord>[
      ListeningDayRecord(date: '2026-11-24', totalMs: 900000, works: []),
    ]);
    await clientDb.applyCrossPlatformSyncData(
      generateDeviceId: () => 'client-dev-1',
      incomingTracks: const <PersistedSyncTrackRow>[
        PersistedSyncTrackRow(
          syncKey: 'rj:RJ654321::01_ear_cleaning.mp3',
          workKey: 'rj:RJ654321',
          relativePath: '01_ear_cleaning.mp3',
          stemKey: 'rj:RJ654321::01_ear_cleaning',
          isFavorite: true,
          favoriteUpdatedAtMs: 500000,
          positionMs: 540000,
          lastPlayedAtMs: 500000,
          updatedAtMs: 500000,
        ),
      ],
      incomingDeviceDayLedger: const {},
      incomingDeviceWorkDayLedger: const {},
      incomingHistory: const [],
      incomingTimeSegments: const [],
      incomingDeletedTimeSegments: const {},
      mergedInterestSettings: const {},
    );

    final serverSecrets = <String, String>{};
    final serverSync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: serverDb),
      platformName: 'windows',
      deviceName: 'Windows-PC',
    );
    final pinnedPaths = <String>{};
    final migratedPaths = <(String, String)>[];
    final lanServer = LanMediaServerService(
      library: libraryFacade,
      syncService: serverSync,
      bindAddress: InternetAddress.loopbackIPv4,
      enableDiscovery: false,
      allowNonWindowsForTest: true,
      serverName: 'Study-PC',
      readPinnedPaths: () => pinnedPaths,
      onPathRenamed: (from, to) async => migratedPaths.add((from, to)),
      togglePinnedPaths: (paths) async {
        for (final path in paths) {
          if (!pinnedPaths.remove(path)) pinnedPaths.add(path);
        }
      },
      readSecret: (k) async => serverSecrets[k],
      writeSecret: (k, v) async {
        if (v == null) {
          serverSecrets.remove(k);
        } else {
          serverSecrets[k] = v;
        }
      },
    );
    addTearDown(() async {
      await lanServer.stopForShutdown(fastShutdown: true);
      lanServer.dispose();
      serverSync.dispose();
    });

    await lanServer.initialize();
    await lanServer.updateSettings(
      const LanServerSettings(
        enabled: true,
        port: 0,
      ),
    );
    expect(lanServer.isRunning, isTrue);
    final port = lanServer.boundPort!;
    final pin = lanServer.accessCode;
    expect(pin.length, 6);

    // 2. Verify unauthenticated /api/v1/works is rejected with 401 while /api/v1/info is public.
    final rawClient = HttpClient();
    addTearDown(() => rawClient.close(force: true));

    final infoReq = await rawClient.getUrl(
      Uri.parse('http://127.0.0.1:$port/api/v1/info'),
    );
    final infoResp = await infoReq.close();
    final infoJson = jsonDecode(await infoResp.transform(utf8.decoder).join()) as Map;
    expect(infoResp.statusCode, HttpStatus.ok);
    expect(infoJson['authRequired'], isTrue);
    expect(infoJson['allowSync'], isFalse);
    expect(LanServerSettings.fromJson(const {}).allowSync, isFalse);
    await lanServer.updateSettings(lanServer.settings.copyWith(allowSync: true));

    final unauthReq = await rawClient.getUrl(
      Uri.parse('http://127.0.0.1:$port/api/v1/works'),
    );
    final unauthResp = await unauthReq.close();
    await unauthResp.drain<void>();
    expect(unauthResp.statusCode, HttpStatus.unauthorized);

    final worksUri = Uri.parse('http://127.0.0.1:$port/api/v1/works');
    final rejectedProbe = await (await rawClient.headUrl(worksUri)).close();
    await rejectedProbe.drain<void>();
    expect(rejectedProbe.statusCode, HttpStatus.unauthorized);
    final probe = await rawClient.headUrl(worksUri);
    probe.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
    final acceptedProbe = await probe.close();
    expect(acceptedProbe.statusCode, HttpStatus.noContent);
    expect(await acceptedProbe.transform(utf8.decoder).join(), isEmpty);

    Future<String> readWorks() async {
      final request = await rawClient.getUrl(worksUri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      return response.transform(utf8.decoder).join();
    }

    final groupKeyReads = libraryService.groupKeyReads;
    final catalogs = await Future.wait([readWorks(), readWorks()]);
    expect(catalogs.last, catalogs.first);
    expect(await readWorks(), catalogs.first);
    expect(libraryService.groupKeyReads, groupKeyReads + 1);

    pinnedPaths.add(workDir.path);
    expect(await readWorks(), contains('"isPinned":true'));
    expect(libraryService.groupKeyReads, groupKeyReads + 2);
    pinnedPaths.clear();

    // Verify sandbox blocks paths outside watched library roots and excluded folders.
    expect(libraryFacade.isActiveAllowedFileSystemPath(trackFile.path), isTrue);
    expect(libraryFacade.isActiveAllowedFileSystemPath(excludedFile.path), isFalse);
    expect(libraryFacade.isActiveAllowedFileSystemPath(outsideFile.path), isFalse);

    // 3. Connect RemoteLibraryController from simulated Android client!
    final clientSecrets = <String, String>{};
    final clientSync = CrossPlatformSyncService(
      repository: SqliteCrossPlatformSyncRepository(database: clientDb),
      platformName: 'android',
      deviceName: 'Phone',
    );
    final launcher = _RecordingPlaybackLauncher();
    final remoteController = RemoteLibraryController(
      syncService: clientSync,
      playbackLauncher: launcher,
      supportDirectoryProvider: () async => tempDir,
      readSecret: (k) async => clientSecrets[k],
      writeSecret: (k, v) async {
        if (v == null) {
          clientSecrets.remove(k);
        } else {
          clientSecrets[k] = v;
        }
      },
    );
    addTearDown(() {
      remoteController.dispose();
      clientSync.dispose();
    });

    final addedSource = await remoteController.addOrUpdateSource(
      name: 'Bedroom Windows LAN',
      type: RemoteMediaSourceType.windowsLan,
      baseUrl: '127.0.0.1:$port',
      secret: pin,
    );
    await remoteController.refreshSource(addedSource.id);
    final works = remoteController.worksFor(addedSource.id);
    expect(works, hasLength(1));
    final remoteWork = works.single;
    expect(remoteWork.rjCode, 'RJ654321');
    expect(remoteWork.title, 'Bedtime Ear Cleaning');
    expect(remoteWork.addedAtMs, 100000);
    expect(remoteWork.lastPlayedAtMs, 200000);
    libraryFacade.updatePlaybackHistory(
      trackPath: trackFile.path,
      position: const Duration(minutes: 1),
      now: DateTime.fromMillisecondsSinceEpoch(300000),
      updatePlayedAt: true,
    );
    final refreshed = (await remoteController.refreshSource(addedSource.id)).single;
    expect(refreshed.addedAtMs, 100000);
    expect(refreshed.lastPlayedAtMs, 300000);
    expect(remoteWork.hasSubtitle, isTrue);
    expect(remoteWork.coverUrl, isNotNull);

    // Verify cover endpoint streams cover.jpg bytes with Bearer PIN.
    final coverReq = await rawClient.getUrl(Uri.parse(remoteWork.coverUrl!));
    coverReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
    final coverResp = await coverReq.close();
    final coverBytes = BytesBuilder();
    await for (final chunk in coverResp) {
      coverBytes.add(chunk);
    }
    expect(coverResp.statusCode, HttpStatus.ok);
    expect(coverBytes.takeBytes(), <int>[0xFF, 0xD8, 0xFF, 0xD9]);

    // Tree excludes ExcludedBonus folder and exposes audio + subtitle + text + cover!
    final tree = await remoteController.ensureWorkTree(remoteWork);
    final names = tree.map((n) => n.title).toList();
    expect(
      names,
      containsAll(<String>[
        '01_ear_cleaning.mp3',
        '01_ear_cleaning.lrc',
        'tracklist.txt',
        'cover.jpg',
      ]),
    );
    expect(names, isNot(contains('ExcludedBonus')));
    expect(
      names.where((name) => name.startsWith('notes-')),
      notesFiles.reversed,
    );
    expect(tree.where((file) => file.title.startsWith('notes-')).every((file) => file.size == 5), isTrue);

    // Verify HTTP 206 Partial Content Range streaming on the track URL!
    final audioNode = tree.firstWhere((n) => n.title == '01_ear_cleaning.mp3');
    expect(audioNode.streamUrl, endsWith('/01_ear_cleaning.mp3'));
    final videoNode = tree.firstWhere((n) => n.title == '02_preview.mp4');
    expect(videoNode.streamUrl, endsWith('/02_preview.mp4'));
    expect(isVideoMediaFile(videoNode.streamUrl!), isTrue);
    expect(videoNode.isVideo, isTrue);

    final destination = await Directory(p.join(tempDir.path, '下载 作品')).create();
    final downloads = AsmrDownloadManager(
      persistTasks: false, stagingDirectoryProvider: () async => tempDir,
    );
    addTearDown(downloads.dispose);
    final completed = downloads.completedTasks.first;
    await downloads.startDownload(
      work: RemoteLibraryWorkDetail.buildDownloadableWork(remoteWork),
      selectedRoots: [audioNode],
      destinationRoot: destination.path,
      conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      saveCover: false,
      saveMetadata: false,
      automaticFileRetryCount: 0,
    );
    final task = await completed.timeout(const Duration(seconds: 8));
    expect(p.isWithin(destination.path, task.workRootPath), isTrue);
    expect(await File(p.join(task.workRootPath, audioNode.title)).readAsBytes(), audioBytes);

    final rangeReq = await rawClient.getUrl(Uri.parse(audioNode.streamUrl!));
    rangeReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
    rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=4-9');
    final rangeResp = await rangeReq.close();
    final sliced = BytesBuilder();
    await for (final chunk in rangeResp) {
      sliced.add(chunk);
    }
    expect(rangeResp.statusCode, HttpStatus.partialContent);
    expect(rangeResp.headers.value(HttpHeaders.contentRangeHeader), 'bytes 4-9/64');
    expect(sliced.takeBytes(), audioBytes.sublist(4, 10));

    // Legacy 4-segment /api/v1/stream/<fileId> remains supported.
    final legacyStreamUri = Uri.parse(audioNode.streamUrl!).replace(
      pathSegments: Uri.parse(audioNode.streamUrl!).pathSegments.take(4).toList(),
    );
    final legacyReq = await rawClient.getUrl(legacyStreamUri);
    legacyReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
    final legacyResp = await legacyReq.close();
    await legacyResp.drain<void>();
    expect(legacyResp.statusCode, HttpStatus.ok);

    // Fresh LAN server instance without prior /tree request still resolves file IDs on stream!
    await AppPreferences.remove('windows_lan_server_settings_v1');
    final restartedServer = LanMediaServerService(
      library: libraryFacade,
      syncService: serverSync,
      bindAddress: InternetAddress.loopbackIPv4,
      enableDiscovery: false,
      allowNonWindowsForTest: true,
      serverName: 'Study-PC-Restarted',
      readSecret: (k) async => serverSecrets[k],
      writeSecret: (k, v) async {
        if (v == null) {
          serverSecrets.remove(k);
        } else {
          serverSecrets[k] = v;
        }
      },
    );
    addTearDown(() async {
      await restartedServer.stopForShutdown(fastShutdown: true);
      restartedServer.dispose();
    });
    await restartedServer.initialize();
    await restartedServer.updateSettings(
      const LanServerSettings(enabled: true, port: 0),
    );
    final restartedStreamUri = Uri.parse(audioNode.streamUrl!).replace(
      port: restartedServer.boundPort!,
    );
    final restartedReq = await rawClient.getUrl(restartedStreamUri);
    restartedReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
    final restartedResp = await restartedReq.close();
    final restartedBytes = await restartedResp.expand((c) => c).toList();
    expect(restartedResp.statusCode, HttpStatus.ok);
    expect(restartedBytes, audioBytes);

    // Verify playing the remote track auto-resumes from synced 9-minute cross-platform position
    // and auto-attaches sibling .lrc subtitle URL in remoteMetadata!
    final launched = await remoteController.playTrack(remoteWork, audioNode);
    expect(launched, isTrue);
    expect(launcher.lastTracks.first.lastPlayedPosition, const Duration(minutes: 9));
    expect(launcher.lastTracks.first.remoteMetadata?['subtitleUrl'], isNotNull);
    expect(launcher.lastTracks.first.isRemoteSource, isTrue);

    const phonePosition = Duration(minutes: 10, seconds: 30);
    await clientSync.saveRemoteTrackProgress(
      launcher.lastTracks.first,
      position: phonePosition,
      playedAt: DateTime.now(),
    );

    final launchedVideo = await remoteController.playTrack(remoteWork, videoNode);
    expect(launchedVideo, isTrue);
    expect(launcher.lastTracks.first.isVideo, isTrue);

    // 4. Verify 1-click bidirectional LAN sync exchanges client & server ledgers in 1 round-trip!
    expect(remoteController.lanSyncEnabled, isFalse);
    await expectLater(
      remoteController.syncWithLanSource(addedSource.id),
      throwsStateError,
    );
    await remoteController.syncAllConfiguredInBackground();
    final worksWithoutSync = await remoteController.pullRefreshAndSync(
      addedSource.id,
      onSyncSummary: (_) => fail('Disabled LAN sync exchanged data'),
    );
    expect(worksWithoutSync, isNotEmpty);
    final beforeSync = (await serverDb.loadAllTracks()).firstWhere(
      (track) => track.path == trackFile.path,
    );
    expect(beforeSync.lastPlayedPosition, isNot(phonePosition));
    await remoteController.setLanSyncEnabled(true);
    final syncSummary = await remoteController.syncWithLanSource(addedSource.id);
    expect(syncSummary.listeningDaysUpdated, greaterThanOrEqualTo(0));
    expect(_daysMap(await serverDb.loadListeningDays())['2026-11-24'], 2100000);
    expect(_daysMap(await clientDb.loadListeningDays())['2026-11-24'], 2100000);

    final syncedTrack = (await serverDb.loadAllTracks()).firstWhere(
      (track) => track.path == trackFile.path,
    );
    expect(syncedTrack.lastPlayedPosition, phonePosition);

    // 5. Verify remote metadata edit + work folder rename updates disk, JSON, and workId!
    final renamedWork = await remoteController.saveWorkDetail(
      remoteWork,
      metadata: DlsiteMetadata(
        rjCode: 'RJ654321',
        workTitle: 'Bedtime Ear Cleaning Remastered',
        circleName: 'SnowCircle',
        voiceActors: const <String>['CV-A', 'CV-B'],
        tags: const <String>['耳かき', 'バイノーラル'],
        rating: 4.95,
      ),
      newFolderName: '[SnowCircle] RJ654321 Remastered',
      preserveDuration: true,
    );
    final expectedNewDirPath = p.join(
      libraryRoot.path,
      '[SnowCircle] RJ654321 Remastered',
    );
    expect(await Directory(expectedNewDirPath).exists(), isTrue);
    expect(await Directory(workDir.path).exists(), isFalse);
    expect(renamedWork.folderName, '[SnowCircle] RJ654321 Remastered');
    expect(renamedWork.title, 'Bedtime Ear Cleaning Remastered');
    expect(renamedWork.voiceActors, <String>['CV-A', 'CV-B']);
    expect(renamedWork.workId, isNot(remoteWork.workId));

    // 6. Verify remote review edit syncs back to Windows LibraryFacade & client sync ledger!
    final reviewedWork = await remoteController.saveWorkReview(
      renamedWork,
      listenStatus: WorkListenStatus.listened,
      userRating: 5,
      reviewText: 'Edited from Android detail page',
    );
    expect(reviewedWork.listenStatus, 'listened');
    expect(reviewedWork.userRating, 5);
    expect(reviewedWork.reviewText, 'Edited from Android detail page');
    final serverSavedDetail = await libraryFacade.loadAudioDetail(
      AudioDetailTarget.libraryRootFolder(expectedNewDirPath),
    );
    expect(serverSavedDetail.detail.listenStatus, WorkListenStatus.listened);
    expect(serverSavedDetail.detail.userRating, 5);
    expect(serverSavedDetail.detail.reviewText, 'Edited from Android detail page');

    // 7. Verify child entry rename renames the audio file on disk and refreshes tree!
    await remoteController.renameWorkEntry(
      reviewedWork,
      relativePath: '01_ear_cleaning.mp3',
      newName: '01_ear_cleaning_fixed',
      isDirectory: false,
      isMedia: true,
    );
    final renamedTrackPath = p.join(
      expectedNewDirPath,
      '01_ear_cleaning_fixed.mp3',
    );
    expect(await File(renamedTrackPath).exists(), isTrue);
    expect(migratedPaths, [
      (PathMatcher.normalize(workDir.path), PathMatcher.normalize(expectedNewDirPath)),
      (PathMatcher.normalize(p.join(expectedNewDirPath, '01_ear_cleaning.mp3')),
        PathMatcher.normalize(renamedTrackPath)),
    ]);
    final refreshedTree = await remoteController.ensureWorkTree(reviewedWork);
    expect(
      refreshedTree.map((n) => n.title),
      contains('01_ear_cleaning_fixed.mp3'),
    );

    // 8. Verify pin toggle + pullRefreshAndSync!
    await remoteController.toggleWorksPinned(
      addedSource.id,
      <String>[reviewedWork.workId],
    );
    expect(
      remoteController.worksFor(addedSource.id).single.isPinned,
      isTrue,
    );
    expect(pinnedPaths, isNotEmpty);

    await clientDb.importListeningBatch('cli-2', const <ListeningDayRecord>[
      ListeningDayRecord(date: '2026-11-25', totalMs: 300000, works: []),
    ]);
    final pulledWorks = await remoteController.pullRefreshAndSync(addedSource.id);
    expect(pulledWorks, hasLength(1));
    expect(_daysMap(await serverDb.loadListeningDays())['2026-11-25'], 300000);

    // 9. Verify allowRemoteEdit = false rejects mutations with 403!
    await lanServer.updateSettings(
      lanServer.settings.copyWith(allowRemoteEdit: false),
    );
    await expectLater(
      remoteController.saveWorkReview(
        reviewedWork,
        listenStatus: WorkListenStatus.replay,
        userRating: 4,
        reviewText: 'Blocked',
      ),
      throwsA(
        isA<HttpException>().having(
          (e) => e.message,
          'message',
          contains('remote_source_edit_disabled'),
        ),
      ),
    );
    await lanServer.updateSettings(
      lanServer.settings.copyWith(allowRemoteEdit: true),
    );

    // 10. Verify non-destructive removal excludes the work from catalog while keeping files on disk!
    await remoteController.commitRemoveWorks(
      addedSource.id,
      <String>[reviewedWork.workId],
    );
    expect(remoteController.worksFor(addedSource.id), isEmpty);
    await remoteController.refreshSource(addedSource.id);
    expect(remoteController.worksFor(addedSource.id), isEmpty);
    expect(await File(renamedTrackPath).exists(), isTrue);
  });
}
