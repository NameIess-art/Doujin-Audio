import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'support/test_persistence_repository.dart';
import 'package:doujin_audio/features/library/application/audio_detail_cache_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_store.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';

void main() {
  test(
    'missing embedded candidates are reused until source or scope changes',
    () async {
      final library = LibraryService();
      addTearDown(library.dispose);
      final original = _track(path: '/work/voice.flac', groupKey: '/work');
      library.library.add(original);
      final gateway = _FakeFileCachePlatformGateway(coversByPath: {});
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        filesystemImageScanner: (_, _) async => [],
      );
      addTearDown(cache.dispose);
      expect(await cache.discoverCoverCandidatesInFolder('/work'), isEmpty);
      expect(await cache.discoverCoverCandidatesInFolder('/work'), isEmpty);
      expect(gateway.resolveTrackCoverPaths, [original.path]);
      library.library[0] = MusicTrack.fromJson({
        ...original.toJson(),
        'fileSizeBytes': 1024,
      });
      await cache.discoverCoverCandidatesInFolder('/work');
      expect(gateway.resolveTrackCoverPaths.length, 2);
      cache.invalidateFolder('/work');
      await cache.discoverCoverCandidatesInFolder('/work');
      expect(gateway.resolveTrackCoverPaths.length, 3);
    },
  );

  test(
    'failed embedded probes are retried rather than cached as absent',
    () async {
      final library = LibraryService()
        ..library.add(_track(path: '/work/voice.flac', groupKey: '/work'));
      addTearDown(library.dispose);
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: {},
        resolveTrackCoverHandler: (_, _) async =>
            throw const FileSystemException('unavailable'),
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        filesystemImageScanner: (_, _) async => [],
      );
      addTearDown(cache.dispose);
      await cache.discoverCoverCandidatesInFolder('/work');
      await cache.discoverCoverCandidatesInFolder('/work');
      expect(gateway.resolveTrackCoverPaths.length, 2);
    },
  );

  test('cancelled candidate discovery stops before the next batch', () async {
    final library = LibraryService()
      ..library.addAll([
        for (var i = 0; i < 12; i++)
          _track(path: '/work/$i.flac', groupKey: '/work'),
      ]);
    addTearDown(library.dispose);
    final started = Completer<void>();
    final release = Completer<String?>();
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: {},
      resolveTrackCoverHandler: (_, _) {
        if (!started.isCompleted) started.complete();
        return release.future;
      },
    );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
      filesystemImageScanner: (_, _) async => [],
    );
    addTearDown(cache.dispose);
    var cancelled = false;
    final pending = cache.discoverCoverCandidatesInFolder(
      '/work',
      isCancelled: () => cancelled,
    );
    await started.future;
    cancelled = true;
    release.complete();
    expect(await pending, isEmpty);
    expect(gateway.resolveTrackCoverPaths.length, lessThanOrEqualTo(4));
  });

  test(
    'candidate discovery reads each content once and rereads on the next request',
    () async {
      final directory = await createTempTestDir('candidate_reads_');
      final first = File('${directory.path}/first.jpg');
      final second = File('${directory.path}/second.jpg');
      await first.writeAsBytes([1, 2, 3]);
      await second.writeAsBytes([1, 2, 3]);
      final library = LibraryService();
      addTearDown(library.dispose);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        filesystemImageScanner: (_, _) async => [first.path, second.path],
      );
      addTearDown(cache.dispose);
      final reads = <String, int>{};
      await IOOverrides.runZoned(
        () async {
          expect(
            await cache.discoverCoverCandidatesInFolder(
              directory.path,
              selectedCoverPath: first.path,
            ),
            [first.path],
          );
          expect(reads, {first.path: 1, second.path: 1});
        },
        createFile: (path) =>
            _ContentReadFile(path == first.path ? first : second, reads),
      );
      await second.writeAsBytes([4, 5, 6]);
      await IOOverrides.runZoned(
        () async {
          expect(
            await cache.discoverCoverCandidatesInFolder(
              directory.path,
              selectedCoverPath: first.path,
            ),
            [first.path, second.path],
          );
          expect(reads, {first.path: 2, second.path: 2});
        },
        createFile: (path) =>
            _ContentReadFile(path == first.path ? first : second, reads),
      );
    },
  );

  for (final kind in [
    'video',
    'native',
    'card',
    'cachePath',
    'nativeCard',
    'nativeCachePath',
    'folderCard',
    'selectedCard',
    'manual',
  ]) {
    for (final delayInitialization in [false, true]) {
      test(
        'Android cold cache repairs automatic artwork and preserves selections ($kind, delayed=$delayInitialization)',
        () async {
          final directory = await createTempTestDir('android_cover_upgrade_');
          final support = Directory('${directory.path}/support');
          final temporary = Directory('${directory.path}/temporary');
          final root = '${support.path}/$coverArtworkStoreDirectoryName';
          final old = File(
            kind.startsWith('nativeC')
                ? '${temporary.path}/doujin_audio_covers/cover_123.jpg'
                : '$root/generated/old.image',
          );
          await old.parent.create(recursive: true);
          await old.writeAsBytes([1]);
          final fresh = File('${directory.path}/native.image');
          await fresh.writeAsBytes([9]);
          final track = _track(
            path:
                '${directory.path}/work/track.${kind == 'video' ? 'mp4' : 'mp3'}',
            groupKey: '${directory.path}/work',
            isSingle: kind != 'folderCard',
            isVideo: kind == 'video',
            coverCachePath: kind == 'cachePath' || kind == 'nativeCachePath'
                ? old.path
                : null,
            manualCoverPath: kind == 'manual' ? old.path : null,
          );
          final index = File('$root/$coverArtworkStoreIndexFileName');
          await index.parent.create(recursive: true);
          await index.writeAsString(
            jsonEncode({
              'version': 2,
              'bindings': {
                'video:${track.path}:0:v3': old.path,
                'native:${track.path}|0|0': old.path,
                'track:${track.path}|0|0|false': old.path,
                'folder:${track.groupKey}': old.path,
              },
              'legacyAliases': <String, String>{},
            }),
          );
          final library = LibraryService()..library.add(track);
          if (kind == 'folderCard') library.addWatchedFolder(track.groupKey);
          addTearDown(library.dispose);
          final details = _MemoryAudioDetailCacheService();
          if (kind == 'card' ||
              kind == 'nativeCard' ||
              kind == 'selectedCard' ||
              kind == 'folderCard') {
            details.seedCardCover(
              kind == 'folderCard'
                  ? AudioDetailTarget.libraryRootFolder(track.groupKey)
                  : AudioDetailTarget.singleAudioFile(track.path),
              old.path,
              selected: kind == 'selectedCard',
            );
          }
          final gateway = _FakeFileCachePlatformGateway(
            coversByPath: {track.path: fresh.path},
            videoFramesByPath: {track.path: fresh.path},
          );
          final storeStarted = Completer<void>();
          final releaseStore = Completer<void>();
          CoverArtworkCacheService createCache({bool delayed = false}) =>
              CoverArtworkCacheService(
                libraryService: library,
                audioDetailCacheService: details,
                fileCacheGateway: gateway,
                artworkStore: CoverArtworkStore(
                  persistentDirectory: () async {
                    if (delayed) {
                      storeStarted.complete();
                      await releaseStore.future;
                    }
                    return support;
                  },
                  temporaryDirectory: () async => temporary,
                  isAndroid: () => true,
                ),
              );
          final cache = createCache(delayed: delayInitialization);
          addTearDown(cache.dispose);
          final initialization = cache.initialize();
          if (!delayInitialization) await initialization;
          var completed = false;
          final resolution =
              (kind == 'folderCard'
                      ? cache.futureForFolder(track.groupKey)
                      : cache.futureForTrack(track))
                  .then((value) {
                    completed = true;
                    return value;
                  });
          if (delayInitialization) {
            await storeStarted.future;
            await Future<void>.delayed(Duration.zero);
            expect(completed, isFalse);
            releaseStore.complete();
          }
          await initialization;
          final resolved = await resolution;
          final selected = kind == 'selectedCard' || kind == 'manual';
          expect(await File(resolved!).readAsBytes(), selected ? [1] : [9]);
          expect(await old.readAsBytes(), [1]);
          if (!selected) expect(resolved, isNot(old.path));
          final restored = createCache();
          addTearDown(restored.dispose);
          await restored.initialize();
          final restoredPath = kind == 'folderCard'
              ? await restored.futureForFolder(track.groupKey)
              : await restored.futureForTrack(track);
          expect(PathMatcher.equalsNormalized(restoredPath!, resolved), isTrue);
        },
      );
    }
  }

  test(
    'Windows retains long-list covers and evicts least recent results',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final service = LibraryService();
      final cover = await _temporaryCoverFile('windows_long_list');
      var downloads = 0;
      var scans = 0;
      final tracks = [
        for (var i = 0; i < 601; i++)
          _track(path: '/library/track_$i.flac', groupKey: '/library'),
      ];
      service.library.addAll(tracks);
      final cache = CoverArtworkCacheService(
        libraryService: service,
        filesystemImageScanner: (_, _) async {
          scans++;
          return [];
        },
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: {
            for (final track in tracks)
              track.path: '/cache/${track.path}.image',
          },
        ),
        remoteCoverDownloader: (_) async {
          downloads++;
          return cover.path;
        },
      );
      addTearDown(cache.dispose);
      addTearDown(service.dispose);
      for (final track in tracks) {
        await cache.futureForTrack(track);
      }
      expect(cache.cachedFutureForTrack(tracks.first), isNotNull);

      for (var i = 0; i < 1200; i++) {
        await cache.futureForFolder('/missing/folder_$i');
        await cache.futureForRemoteCover('https://cover/$i');
      }
      final firstFolder = cache.cachedFutureForFolder('/missing/folder_0');
      final firstRemote = cache.cachedFutureForRemoteCover('https://cover/0');
      expect(firstFolder, isNotNull);
      expect(firstRemote, isNotNull);
      final scansBeforeReturn = scans;
      expect(await cache.futureForFolder('/missing/folder_0'), isNull);
      expect(await cache.futureForRemoteCover('https://cover/0'), cover.path);
      expect(scans, scansBeforeReturn);
      expect(downloads, 1200);
      await cache.futureForFolder('/missing/folder_1200');
      await cache.futureForRemoteCover('https://cover/1200');
      expect(
        cache.cachedFutureForFolder('/missing/folder_0'),
        same(firstFolder),
      );
      expect(
        cache.cachedFutureForRemoteCover('https://cover/0'),
        same(firstRemote),
      );
      expect(cache.cachedFutureForFolder('/missing/folder_1'), isNull);
      expect(cache.cachedFutureForRemoteCover('https://cover/1'), isNull);

      cache.invalidateFolder('/missing/folder_0');
      expect(cache.cachedFutureForFolder('/missing/folder_0'), isNull);
      await cache.futureForFolder('/missing/folder_0');
      expect(scans, greaterThan(scansBeforeReturn));
    },
  );

  test('import batch invalidates covers only after the final commit', () async {
    final library = LibraryService();
    final cache = CoverArtworkCacheService(libraryService: library);
    final facade = LibraryFacade.create(
      databaseRepository: _MemoryTestPersistenceRepository(),
      service: library,
    )..configurePersistence(enabled: false);
    facade.attachCoverArtworkCacheService(() => cache);
    addTearDown(facade.dispose);
    await facade.beginLibraryBatch();
    for (var batch = 0; batch < 3; batch++) {
      facade.addOrReplaceTracks([
        for (var index = 0; index < 120; index++)
          _track(
            path: '/library/work/${batch * 120 + index}.mp3',
            groupKey: '/library/work',
          ),
      ]);
      expect(cache.generation, 0);
    }
    await facade.endLibraryBatch();
    expect(cache.generation, 1);
    expect(facade.library, hasLength(360));
  });

  test('catalog invalidation skips scanning the catalog for local batches', () {
    final tracks = [
      for (var index = 0; index < 2000; index++)
        _track(path: '/library/work/$index.mp3', groupKey: '/library/work'),
    ];
    final counted = _CountingTrackList(tracks);
    final library = LibraryService()..library = counted;
    final cache = CoverArtworkCacheService(libraryService: library);
    addTearDown(cache.dispose);
    addTearDown(library.dispose);

    cache.invalidateCatalogTracks(tracks.sublist(0, 120));

    expect(counted.reads, 0);
    expect(cache.generation, 1);
    expect(cache.revisionForScope('/library/work').revision, 1);
  });

  test('large invalidations retire old zero revisions across rollover', () {
    final library = LibraryService();
    final cache = CoverArtworkCacheService(libraryService: library);
    addTearDown(cache.dispose);
    addTearDown(library.dispose);
    final initial = cache.revisionForScope('/library/0');
    cache.invalidateFolders([for (var i = 0; i < 2500; i++) '/library/$i']);
    final retired = cache.revisionForScope('/library/0');
    expect(retired.epoch, greaterThan(initial.epoch));
    expect(retired.revision, 0);
    cache.invalidateFolder('/library/0');
    expect(cache.revisionForScope('/library/0'), isNot(retired));
  });

  test('scope revisions preserve unrelated covers and recognize aliases', () {
    final library = LibraryService();
    final cache = CoverArtworkCacheService(libraryService: library);
    addTearDown(cache.dispose);
    addTearDown(library.dispose);
    const saf =
        'content://com.android.externalstorage.documents/tree/'
        'primary%3AMusic/document/primary%3AMusic%2FWork';
    const alias =
        'content://com.android.externalstorage.documents/tree/'
        'primary%3AMusic::Work';
    final other = cache.revisionForScope('/library/other');

    cache.invalidateFolders([r'C:\Music\Work', saf]);

    expect(cache.revisionForScope('c:/music/work').revision, 1);
    expect(cache.revisionForScope(alias), cache.revisionForScope(saf));
    expect(cache.revisionForScope('/library/other'), other);
    cache.invalidateAll();
    expect(cache.revisionForScope('/library/other'), isNot(other));
  });

  test(
    'clearing retires delayed SAF discoveries without awaiting native IO',
    () async {
      final support = await createTempTestDir('cover_clear_discovery_');
      final nativeImage = File('${support.path}/native.jpg');
      await nativeImage.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
      const root = 'content://library/work';
      const source = '$root/cover.jpg';
      final pending = Completer<List<CoverImageReference>>();
      final discoveryStarted = Completer<void>();
      var scans = 0;
      final library = LibraryService();
      final store = CoverArtworkStore(persistentDirectory: () async => support);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        artworkStore: store,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: {},
          discoveredImages: (_) {
            scans++;
            if (!discoveryStarted.isCompleted) discoveryStarted.complete();
            return pending.future;
          },
        ),
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      await cache.initialize();
      final stale = cache.discoverCoverImageReferencesInFolder(root);
      final staleFailure = expectLater(stale, throwsStateError);
      await discoveryStarted.future;
      expect(scans, 1);
      await cache.clearPersistentCache();
      expect(pending.isCompleted, isFalse);
      pending.complete([
        CoverImageReference(displayPath: nativeImage.path, sourcePath: source),
      ]);
      await staleFailure;
      expect(
        store.resolvedPath(
          'source-image:${PathMatcher.equivalenceKey(source)}',
        ),
        isNull,
      );
      expect(
        await Directory(store.rootPath!)
            .list(recursive: true)
            .where((item) => item is File && item.path.endsWith('.image'))
            .toList(),
        isEmpty,
      );
      final fresh = await cache.discoverCoverImageReferencesInFolder(root);
      expect(scans, 2);
      expect(fresh.single.displayPath, isNot(nativeImage.path));
      expect(await File(fresh.single.displayPath).readAsBytes(), [
        0xff,
        0xd8,
        0xff,
        0xd9,
      ]);
    },
  );

  test(
    'explicit directory refresh rescans images without invalidating cover bindings',
    () async {
      final support = await createTempTestDir('cover_directory_refresh_');
      final first = File('${support.path}/first.jpg');
      final next = File('${support.path}/next.jpg');
      await first.writeAsBytes([1, 2, 3]);
      await next.writeAsBytes([4, 5, 6]);
      var current = [first.path];
      var scans = 0;
      final library = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: library,
        artworkStore: CoverArtworkStore(
          persistentDirectory: () async => support,
        ),
        filesystemImageScanner: (_, _) async {
          scans++;
          return current;
        },
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      expect(
        (await cache.discoverCoverImageReferencesInFolder(
          support.path,
        )).single.sourcePath,
        first.path,
      );
      current = [next.path];
      expect(
        (await cache.discoverCoverImageReferencesInFolder(
          support.path,
          refresh: true,
        )).single.sourcePath,
        next.path,
      );
      expect(scans, 2);
    },
  );

  test('verified warm covers perform no filesystem lookups', () async {
    final support = await createTempTestDir('cover_warm_no_io_');
    final track = _track(
      path: '${support.path}/voice.flac',
      groupKey: '',
      isSingle: true,
    );
    final store = CoverArtworkStore(persistentDirectory: () async => support);
    final saved = await store.putBytes(
      logicalKey: 'track:${PathMatcher.normalize(track.path)}|0|0|false',
      bytes: [1, 2, 3],
    );
    final library = LibraryService();
    final cache = CoverArtworkCacheService(
      libraryService: library,
      artworkStore: store,
      fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: {}),
    );
    addTearDown(cache.dispose);
    addTearDown(library.dispose);
    expect(await cache.futureForTrack(track), saved);
    var lookups = 0;
    await IOOverrides.runZoned(
      () async {
        for (var index = 0; index < 5; index++) {
          var sync = false;
          unawaited(cache.futureForTrack(track).then<void>((_) => sync = true));
          expect(sync, isTrue);
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(lookups, 0);
      },
      createFile: (value) {
        lookups++;
        throw StateError('Warm cover unexpectedly touched $value');
      },
    );
  });

  test(
    'temporary manual covers are moved through the catalog owner before clearing',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'manual_cover_support_',
      );
      final temporary = await Directory.systemTemp.createTemp(
        'manual_cover_temp_',
      );
      addTearDown(() => support.delete(recursive: true));
      addTearDown(() => temporary.delete(recursive: true));
      final image = File('${temporary.path}/selected.jpg');
      await image.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
      final track = _track(
        path: '${support.path}/voice.flac',
        groupKey: '',
        isSingle: true,
      ).copyWith(manualCoverPath: image.path);
      final library = LibraryService()
        ..addOrReplaceTracks([track], persist: false);
      final persistenceStarted = Completer<void>();
      final releasePersistence = Completer<void>();
      addTearDown(() {
        if (!releasePersistence.isCompleted) releasePersistence.complete();
      });
      final cache = CoverArtworkCacheService(
        libraryService: library,
        persistentDirectory: () async => support,
        temporaryDirectory: () async => temporary,
        persistRetargetedManualCovers: (tracks) async {
          expect(tracks.single.original, same(track));
          persistenceStarted.complete();
          await releasePersistence.future;
          library.addOrReplaceTracks(
            tracks
                .map(
                  (selection) => selection.original.copyWith(
                    manualCoverPath: selection.savedPath,
                  ),
                )
                .toList(),
            persist: false,
            mergeExistingState: false,
          );
        },
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      var prepared = false;
      final prepare = cache.prepareManualCoversForCacheClear().then(
        (_) => prepared = true,
      );
      await persistenceStarted.future;
      expect(prepared, isFalse);
      releasePersistence.complete();
      await prepare;
      await image.delete();
      await cache.clearPersistentCache();
      final selected = library.trackByPath(track.path)!.manualCoverPath!;
      expect(selected, contains('portable_card_covers'));
      expect(await File(selected).readAsBytes(), [0xff, 0xd8, 0xff, 0xd9]);
      expect(
        await cache.futureForTrack(library.trackByPath(track.path)),
        selected,
      );
    },
  );

  test(
    'equivalent Windows track paths share a synchronous warm result',
    () async {
      const original = r'C:\作品\Audio Folder\Voice.flac';
      const equivalent = 'c:/作品/audio folder/voice.flac';
      const cover = 'content://covers/shared';
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: {original: cover},
      );
      final library = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      final first = _track(path: original, groupKey: '', isSingle: true);
      final second = _track(path: equivalent, groupKey: '', isSingle: true);
      expect(await cache.futureForTrack(first), cover);
      var synchronous = false;
      unawaited(
        cache.futureForTrack(second).then<void>((_) => synchronous = true),
      );
      expect(synchronous, isTrue);
      expect(cache.resolvedForTrack(second), cover);
      expect(gateway.resolveTrackCoverPaths, [original]);
    },
  );

  test(
    'unrelated folder invalidation preserves in-flight track and playback covers',
    () async {
      final result = Completer<String?>();
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: {},
        resolveTrackCoverHandler: (_, _) => result.future,
      );
      final library = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      final track = _track(
        path: '/work/voice.flac',
        groupKey: '',
        isSingle: true,
      );
      final pending = cache.futureForPlaybackTrack(track);
      await Future<void>.delayed(Duration.zero);
      cache.invalidateFolder('/other/work');
      expect(cache.futureForPlaybackTrack(track), same(pending));
      result.complete('content://covers/preserved');
      expect(await pending, 'content://covers/preserved');
      expect(gateway.resolveTrackCoverPaths, [track.path]);
    },
  );

  test(
    'disposal ends in-flight playback covers without restarting lookup',
    () async {
      final started = Completer<void>();
      final release = Completer<String?>();
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: {},
        resolveTrackCoverHandler: (_, _) {
          if (!started.isCompleted) started.complete();
          return release.future;
        },
      );
      final library = LibraryService();
      addTearDown(library.dispose);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );
      addTearDown(cache.dispose);
      final track = _track(
        path: '/work/voice.flac',
        groupKey: '',
        isSingle: true,
      );
      final pending = cache.futureForPlaybackTrack(track);
      await started.future;
      await cache.dispose();
      release.complete('content://covers/disposed');
      expect(await pending, isNull);
      expect(await cache.futureForPlaybackTrack(track), isNull);
      expect(gateway.resolveTrackCoverPaths, [track.path]);
    },
  );

  test(
    'manual cached cover survives explicit cache clear and service recreation',
    () async {
      final support = await createTempTestDir('manual_cover_preserve_');
      final folder = '${support.path}${Platform.pathSeparator}work';
      final library = LibraryService()..addWatchedFolder(folder);
      final repository = _MemoryTestPersistenceRepository();
      final store = CoverArtworkStore(persistentDirectory: () async => support);
      final source = await store.putBytes(
        logicalKey: 'selected',
        bytes: [0xff, 0xd8, 0xff, 0xd9],
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        databaseRepository: repository,
        artworkStore: store,
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      await cache.setFolderCoverSelection(folder, source!, newlySaved: true);
      await cache.clearPersistentCache();
      final restarted = CoverArtworkCacheService(
        libraryService: library,
        databaseRepository: repository,
        persistentDirectory: () async => support,
      );
      addTearDown(restarted.dispose);
      await restarted.initialize();
      final selected = await restarted.futureForFolder(folder);
      expect(selected, contains('portable_card_covers'));
      expect(await File(selected!).readAsBytes(), [0xff, 0xd8, 0xff, 0xd9]);
      expect(await File(source).exists(), isFalse);
    },
  );

  test(
    'clear waits for accepted cover writes and rejects later selections',
    () async {
      final support = await createTempTestDir('cover_write_clear_');
      final store = CoverArtworkStore(persistentDirectory: () async => support);
      final selected = (await store.putBytes(
        logicalKey: 'selected',
        bytes: [0xff, 0xd8, 0xff, 0xd9],
      ))!;
      final folder = '${support.path}/work';
      final target = AudioDetailTarget.libraryRootFolder(folder);
      final library = LibraryService()..addWatchedFolder(folder);
      final details = _MemoryAudioDetailCacheService();
      final cache = CoverArtworkCacheService(
        libraryService: library,
        audioDetailCacheService: details,
        artworkStore: store,
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      await cache.initialize();
      final saving = Completer<void>();
      final releaseSave = Completer<void>();
      addTearDown(() {
        if (!releaseSave.isCompleted) releaseSave.complete();
      });
      final save = cache.withPreservedCoverReference(selected, () async {
        saving.complete();
        await releaseSave.future;
        return details.saveCardCoverPath(target, selected, selected: true);
      });
      await saving.future;
      var temporaryCleared = false;
      final clear = cache.clearPersistentCache(
        clearTemporaryCaches: () async {
          temporaryCleared = true;
          final path = (await details.loadCardCoverSelection(target)).path;
          expect(path, contains('portable_card_covers'));
          expect(await File(path!).exists(), isTrue);
          return 0;
        },
      );
      await expectLater(
        cache.withPreservedCoverReference(
          selected,
          () async => fail('late save'),
        ),
        throwsA(isA<AudioDetailOperationCancelled>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(temporaryCleared, isFalse);
      expect(await File(selected).exists(), isTrue);
      releaseSave.complete();
      expect(await save, selected);
      await clear;
      final preserved = (await details.loadCardCoverSelection(target)).path!;
      expect(await File(preserved).readAsBytes(), [0xff, 0xd8, 0xff, 0xd9]);
      expect(await File(selected).exists(), isFalse);
    },
  );

  test(
    'concurrent clear protects manual covers once and counts both caches',
    () async {
      final support = await createTempTestDir('cover_clear_manual_');
      final store = CoverArtworkStore(persistentDirectory: () async => support);
      final selected = await store.putBytes(
        logicalKey: 'selected',
        bytes: [0xff, 0xd8, 0xff, 0xd9],
      );
      final track = _track(
        path: '${support.path}/library/voice.flac',
        groupKey: '',
        isSingle: true,
        manualCoverPath: selected,
      );
      final library = LibraryService()
        ..addOrReplaceTracks([track], persist: false);
      final saving = Completer<void>();
      final releaseSave = Completer<void>();
      addTearDown(() {
        if (!releaseSave.isCompleted) releaseSave.complete();
      });
      var saves = 0;
      var clears = 0;
      final cache = CoverArtworkCacheService(
        libraryService: library,
        artworkStore: store,
        persistRetargetedManualCovers: (tracks) async {
          saves++;
          saving.complete();
          await releaseSave.future;
          library.addOrReplaceTracks(
            tracks
                .map(
                  (item) =>
                      item.original.copyWith(manualCoverPath: item.savedPath),
                )
                .toList(),
            persist: false,
            mergeExistingState: false,
          );
        },
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      final first = cache.clearPersistentCache(
        clearTemporaryCaches: () async {
          clears++;
          final path = library.trackByPath(track.path)!.manualCoverPath!;
          expect(path, contains('portable_card_covers'));
          expect(await File(path).exists(), isTrue);
          return 11;
        },
      );
      await saving.future;
      final second = cache.clearPersistentCache(
        clearTemporaryCaches: () async {
          fail('A concurrent clear must reuse the original operation.');
        },
      );
      expect(second, same(first));
      expect(clears, 0);
      releaseSave.complete();
      expect(await first, 15);
      expect(await second, 15);
      expect(saves, 1);
      expect(clears, 1);
      expect(await File(selected!).exists(), isFalse);
      final preserved = library.trackByPath(track.path)!.manualCoverPath!;
      expect(await File(preserved).readAsBytes(), [0xff, 0xd8, 0xff, 0xd9]);
      expect(
        await cache.futureForTrack(library.trackByPath(track.path)),
        preserved,
      );
    },
  );

  test(
    'failed temporary clear releases the gate and permits a fresh clear',
    () async {
      final support = await createTempTestDir('cover_clear_retry_');
      final store = CoverArtworkStore(persistentDirectory: () async => support);
      final cover = await store.putBytes(
        logicalKey: 'generated',
        bytes: [1, 2, 3],
      );
      final library = LibraryService();
      var downloads = 0;
      final cache = CoverArtworkCacheService(
        libraryService: library,
        artworkStore: store,
        remoteCoverDownloader: (_) async {
          downloads++;
          return cover;
        },
      );
      addTearDown(cache.dispose);
      addTearDown(library.dispose);
      await expectLater(
        cache.clearPersistentCache(
          clearTemporaryCaches: () async =>
              throw StateError('temporary_clear_failed'),
        ),
        throwsStateError,
      );
      expect(await File(cover!).exists(), isTrue);
      expect(
        await cache.futureForRemoteCover('https://example.com/retry.jpg'),
        cover,
      );
      expect(downloads, 1);
      expect(
        await cache.clearPersistentCache(clearTemporaryCaches: () async => 5),
        8,
      );
      expect(await File(cover).exists(), isFalse);
      expect(
        cache.resolvedForRemoteCover('https://example.com/retry.jpg'),
        isNull,
      );
    },
  );

  test(
    'deleted persisted track artwork retires its resolved memory path',
    () async {
      final directory = await createTempTestDir('stored_cover_deleted_');
      final track = _track(
        path: '${directory.path}${Platform.pathSeparator}voice.flac',
        groupKey: '',
        isSingle: true,
      );
      final store = CoverArtworkStore(
        persistentDirectory: () async => directory,
      );
      final key = 'track:${PathMatcher.normalize(track.path)}|0|0|false';
      final saved = await store.putBytes(
        logicalKey: key,
        bytes: <int>[1, 2, 3],
      );
      final gateway = _FakeFileCachePlatformGateway(coversByPath: const {});
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        artworkStore: store,
        fileCacheGateway: gateway,
      );
      expect(await cache.futureForTrack(track), saved);
      expect(cache.resolvedForTrack(track), saved);
      await File(saved!).delete();
      // Warm lookups render immediately; the decoder reports a missing artifact.
      expect(await cache.futureForTrack(track), saved);
      cache.reportArtworkReadFailure(saved);
      await _waitForCoverRepair(() => cache.resolvedForTrack(track) == null);
      expect(await cache.futureForTrack(track), isNull);
      expect(store.resolvedPath(key), isNull);
      expect(cache.resolvedForTrack(track), isNull);
      expect(gateway.resolveTrackCoverPaths, <String>[track.path]);
    },
  );

  test(
    'old folder selection validation cannot erase a new selection',
    () async {
      final cover = await _temporaryCoverFile('folder_selection_stat_race');
      final folder = cover.parent.path;
      final repository = _MemoryTestPersistenceRepository();
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..addWatchedFolder(folder),
        databaseRepository: repository,
        fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
      );
      final track = _track(
        path: '$folder${Platform.pathSeparator}voice.flac',
        groupKey: folder,
      );
      await cache.setFolderCoverSelection(folder, cover.path, newlySaved: true);
      await cover.delete();
      final missingStat = await cover.stat();
      final stat = Completer<FileStat>();
      final started = Completer<void>();
      final oldLookup = IOOverrides.runZoned(
        () => cache.futureForTrack(track),
        createFile: (value) {
          expect(value, cover.path);
          if (!started.isCompleted) started.complete();
          return _DelayedManualStatFile(value, stat.future);
        },
      );
      await started.future;
      const replacement = 'content://covers/new-selection.jpg';
      await cache.setFolderCoverSelection(
        folder,
        replacement,
        newlySaved: true,
      );
      final committedGeneration = cache.generation;
      stat.complete(missingStat);

      expect(await oldLookup, replacement);
      expect(cache.generation, committedGeneration);
      expect(cache.resolvedForFolder(folder), replacement);
      final saved =
          json.decode(
                (await repository.loadAppSetting(
                  'folder_cover_selections_v1',
                ))!,
              )
              as Map<String, dynamic>;
      expect(saved[PathMatcher.normalize(folder)], replacement);
      expect(await cache.futureForTrack(track), replacement);
    },
  );

  test('retired manual validation keeps its replacement in flight', () async {
    final cover = (await _temporaryCoverFile('manual_validation_race')).path;
    final usableStat = await File(cover).stat();
    final oldStat = Completer<FileStat>();
    final newStat = Completer<FileStat>();
    final oldStarted = Completer<void>();
    final newStarted = Completer<void>();
    var validations = 0;
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
    );
    final track = _track(
      path: '/single/manual.flac',
      groupKey: '',
      isSingle: true,
      manualCoverPath: cover,
    );
    final trackFile = File(track.path);

    await IOOverrides.runZoned(
      () async {
        final oldLookup = cache.futureForTrack(track);
        await oldStarted.future;
        cache.trimMemory();
        final newLookup = cache.futureForTrack(track);
        await newStarted.future;
        oldStat.complete(usableStat);
        expect(await oldLookup, isNull);
        final joinedLookup = cache.futureForTrack(track);
        expect(joinedLookup, same(newLookup));
        await Future<void>.delayed(Duration.zero);
        expect(validations, 2);
        newStat.complete(usableStat);
        expect(await joinedLookup, cover);
        expect(cache.resolvedForTrack(track), cover);
      },
      createFile: (value) {
        if (value != cover) return trackFile;
        validations++;
        if (validations == 1) {
          oldStarted.complete();
          return _DelayedManualStatFile(value, oldStat.future);
        }
        if (!newStarted.isCompleted) newStarted.complete();
        return _DelayedManualStatFile(value, newStat.future);
      },
    );
  });

  test(
    'committing a folder cover refreshes lookups started during selection',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_selection_refresh_',
      );
      final externalDirectory = await Directory.systemTemp.createTemp(
        'cover_selection_external_',
      );
      addTearDown(() async {
        await directory.delete(recursive: true);
        await externalDirectory.delete(recursive: true);
      });
      final first = File('${directory.path}${Platform.pathSeparator}first.jpg');
      final second = File(
        '${directory.path}${Platform.pathSeparator}second.jpg',
      );
      final selectedSecond = File(
        '${externalDirectory.path}${Platform.pathSeparator}selected-second.jpg',
      );
      await first.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);
      await second.writeAsBytes([0xff, 0xd8, 0xff, 0xd9, 0x01]);
      await selectedSecond.writeAsBytes([0xff, 0xd8, 0xff, 0xd9, 0x01]);
      final scanGate = Completer<List<String>>();
      var delayScan = false;
      final track = _track(
        path: '${directory.path}${Platform.pathSeparator}track.flac',
        groupKey: directory.path,
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        filesystemImageScanner: (_, _) async =>
            delayScan ? scanGate.future : [first.path, second.path],
      );
      await cache.setFolderCoverSelection(directory.path, first.path);
      delayScan = true;
      final selection = cache.setFolderCoverSelection(
        directory.path,
        selectedSecond.path,
      );
      final duringSelectionGeneration = cache.generation;
      expect(await cache.futureForFolder(directory.path), first.path);
      expect(await cache.futureForPlaybackTrack(track), first.path);
      scanGate.complete([first.path, second.path]);
      expect(await selection, selectedSecond.path);
      expect(await cache.futureForFolder(directory.path), selectedSecond.path);
      expect(await cache.futureForTrack(track), selectedSecond.path);
      expect(await cache.futureForPlaybackTrack(track), selectedSecond.path);
      expect(cache.generation, greaterThan(duringSelectionGeneration));
    },
  );

  test('folder cover future reuses the same in-flight lookup', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_test_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cache = CoverArtworkCacheService(libraryService: LibraryService());

    final first = cache.futureForFolder(directory.path);
    final second = cache.futureForFolder(directory.path);

    expect(identical(first, second), isTrue);
    expect(await first, isNull);
  });

  test(
    'reading a persisted folder cover does not save the same detail again',
    () async {
      final cover = await _temporaryCoverFile('folder_detail_read');
      final folder = cover.parent.path;
      final library = LibraryService()..addWatchedFolder(folder);
      addTearDown(library.dispose);
      final details = _MemoryAudioDetailCacheService();
      addTearDown(details.dispose);
      details.seedCardCover(
        AudioDetailTarget.libraryRootFolder(folder),
        cover.path,
        selected: false,
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        audioDetailCacheService: details,
        artworkStore: CoverArtworkStore(
          persistentDirectory: () async => cover.parent,
        ),
      );
      addTearDown(cache.dispose);
      expect(await cache.futureForFolder(folder), cover.path);
      expect(details.loadedTargets, hasLength(1));
      expect(details.savedTargets, isEmpty);
    },
  );

  test(
    'cold track requests share lookup before the artwork store is ready',
    () async {
      final directory = await createTempTestDir('track_cover_lookup_');
      final cover = await File(
        '${directory.path}/manual.jpg',
      ).writeAsBytes([1]);
      final storeDirectory = Completer<Directory>();
      final library = LibraryService();
      addTearDown(library.dispose);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        artworkStore: CoverArtworkStore(
          persistentDirectory: () => storeDirectory.future,
        ),
      );
      addTearDown(cache.dispose);
      final track = _track(
        path: '${directory.path}/voice.flac',
        groupKey: '',
        isSingle: true,
        manualCoverPath: cover.path,
      );
      final requests = List.generate(24, (_) => cache.futureForTrack(track));
      storeDirectory.complete(directory);
      expect(await Future.wait(requests), everyElement(cover.path));
      expect(
        requests.every((future) => identical(future, requests.first)),
        isTrue,
      );
    },
  );

  test('remote cover future reuses the same in-flight download', () async {
    final cover = await _temporaryCoverFile('remote_inflight');
    final completer = Completer<String?>();
    var downloads = 0;
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      remoteCoverDownloader: (url) {
        downloads += 1;
        return completer.future;
      },
    );

    final first = cache.futureForRemoteCover('https://example.com/cover.jpg');
    final second = cache.futureForRemoteCover('https://example.com/cover.jpg');

    expect(identical(first, second), isTrue);
    expect(downloads, 1);

    completer.complete(cover.path);
    expect(await first, cover.path);
    expect(
      cache.resolvedForRemoteCover(' https://example.com/cover.jpg '),
      cover.path,
    );
  });

  test('resolved remote cover reuses its completed future', () async {
    final cover = await _temporaryCoverFile('remote_resolved_future');
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      remoteCoverDownloader: (_) async => cover.path,
    );
    addTearDown(cache.dispose);
    const url = 'https://example.com/resolved-cover.jpg';

    await cache.futureForRemoteCover(url);
    final second = cache.futureForRemoteCover(url);
    final third = cache.futureForRemoteCover(url);

    expect(identical(second, third), isTrue);
    expect(await second, cover.path);
  });

  test('ASMR remote covers use the gateway language header', () {
    expect(
      remoteCoverRequestHeadersForUrl(
        'https://api.asmr-300.com/api/cover/123.jpg',
      )[HttpHeaders.acceptLanguageHeader],
      'zh-CN,zh;q=0.9,en;q=0.8',
    );
    expect(
      remoteCoverRequestHeadersForUrl('https://example.com/cover.jpg'),
      isEmpty,
    );
    expect(
      remoteCoverRequestHeadersForUrl('https://pic.weeabo0.xyz/RJ000001.jpg'),
      {'Referer': 'https://japaneseasmr.com/'},
    );
    expect(
      remoteCoverRequestHeadersForUrl(
        'https://pic.weeabo0.xyz.example.com/a.jpg',
      ),
      isEmpty,
    );
  });

  test(
    'tracks with the same remote cover share the resolved cache path',
    () async {
      final cover = await _temporaryCoverFile('shared_remote');
      var downloads = 0;
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        remoteCoverDownloader: (url) async {
          downloads += 1;
          return cover.path;
        },
      );
      final first = MusicTrack(
        path: 'https://example.com/audio-a.mp3',
        displayName: 'A',
        groupKey: 'remote-a',
        groupTitle: 'Remote',
        groupSubtitle: 'Remote',
        isSingle: false,
        remoteCoverUrl: 'https://example.com/cover.jpg',
      );
      final second = MusicTrack(
        path: 'https://example.com/audio-b.mp3',
        displayName: 'B',
        groupKey: 'remote-b',
        groupTitle: 'Remote',
        groupSubtitle: 'Remote',
        isSingle: false,
        remoteCoverUrl: ' https://example.com/cover.jpg ',
      );

      final firstPath = await cache.futureForTrack(first);
      final secondPath = await cache.futureForTrack(second);

      expect(firstPath, secondPath);
      expect(downloads, 1);
      expect(cache.resolvedForTrack(first), firstPath);
      expect(cache.resolvedForTrack(second), firstPath);
    },
  );

  test('remote cover search key normalizes whitespace and trailing slash', () {
    expect(
      remoteCoverSearchKey(' https://example.com/cover.jpg/ '),
      remoteCoverSearchKey('https://example.com/cover.jpg'),
    );
  });

  test('remote cover miss uses shared retry cooldown', () async {
    final cover = await _temporaryCoverFile('remote_retry');
    var downloads = 0;
    var now = DateTime(2026);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      now: () => now,
      remoteCoverDownloader: (_) async {
        downloads += 1;
        return downloads == 1 ? null : cover.path;
      },
    );

    expect(
      await cache.futureForRemoteCover('https://example.com/cover.jpg'),
      isNull,
    );
    expect(
      await cache.futureForRemoteCover('https://example.com/cover.jpg'),
      isNull,
    );
    expect(downloads, 1);

    now = now.add(const Duration(seconds: 10));
    expect(
      await cache.futureForRemoteCover('https://example.com/cover.jpg'),
      cover.path,
    );
    expect(downloads, 2);
    expect(
      cache.resolvedForRemoteCover('https://example.com/cover.jpg'),
      cover.path,
    );
  });

  test('remote cover retry delay doubles and caps at five minutes', () async {
    var downloads = 0;
    var now = DateTime(2026);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      now: () => now,
      remoteCoverDownloader: (_) async {
        downloads++;
        return null;
      },
    );
    const retryDelays = <Duration>[
      Duration(seconds: 10),
      Duration(seconds: 20),
      Duration(seconds: 40),
      Duration(seconds: 80),
      Duration(seconds: 160),
      Duration(seconds: 300),
    ];

    for (var attempt = 0; attempt < retryDelays.length; attempt++) {
      expect(
        await cache.futureForRemoteCover('https://example.com/missing.jpg'),
        isNull,
      );
      expect(downloads, attempt + 1);
      expect(
        await cache.futureForRemoteCover('https://example.com/missing.jpg'),
        isNull,
      );
      expect(downloads, attempt + 1);
      now = now.add(retryDelays[attempt]);
    }
  });

  test('playback cover miss remains retryable', () async {
    final cover = await _temporaryCoverFile('playback_remote_retry');
    var downloads = 0;
    var now = DateTime(2026);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      now: () => now,
      remoteCoverDownloader: (_) async {
        downloads += 1;
        return downloads == 1 ? null : cover.path;
      },
    );
    final track = MusicTrack(
      path: 'https://example.com/audio.mp3',
      displayName: 'Remote audio',
      groupKey: 'remote',
      groupTitle: 'Remote',
      groupSubtitle: 'Remote',
      isSingle: false,
      remoteCoverUrl: 'https://example.com/cover.jpg',
    );

    expect(await cache.futureForPlaybackTrack(track), isNull);
    expect(await cache.futureForPlaybackTrack(track), isNull);
    expect(downloads, 1);
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(seconds: 10));
    expect(await cache.futureForPlaybackTrack(track), cover.path);
    expect(downloads, 2);
  });

  test('remote cover downloads never exceed four concurrent tasks', () async {
    final cover = await _temporaryCoverFile('remote_concurrency');
    final release = Completer<void>();
    var active = 0;
    var peak = 0;
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      remoteCoverDownloader: (_) async {
        active++;
        if (active > peak) peak = active;
        await release.future;
        active--;
        return cover.path;
      },
    );

    final futures = <Future<String?>>[
      for (var index = 0; index < 8; index++)
        cache.futureForRemoteCover('https://example.com/$index.jpg'),
    ];
    await Future<void>.delayed(Duration.zero);

    expect(active, 4);
    expect(peak, 4);
    release.complete();
    expect(await Future.wait(futures), everyElement(cover.path));
    expect(peak, 4);
  });

  test(
    'remote cover download streams valid images and removes partials',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'remote_cover_stream_',
      );
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      const testMaxRemoteBytes = 64 * 1024;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path == '/valid') {
          request.response.add(pngBytes);
        } else if (request.uri.path == '/too-large') {
          request.response.contentLength = testMaxRemoteBytes + 1;
          request.response.add(List<int>.filled(testMaxRemoteBytes + 1, 0));
        } else if (request.uri.path == '/chunked-too-large') {
          request.response.headers.chunkedTransferEncoding = true;
          request.response.add(List<int>.filled(testMaxRemoteBytes + 1, 0));
        } else {
          request.response.add(utf8.encode('not an image'));
        }
        await request.response.close();
      });
      addTearDown(() async {
        await server.close(force: true);
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        persistentDirectory: () async => directory,
        maxRemoteCoverBytes: testMaxRemoteBytes,
      );
      addTearDown(cache.dispose);
      String url(String path) =>
          'http://${server.address.address}:${server.port}/$path';

      final validPath = await cache.futureForRemoteCover(url('valid'));
      expect(validPath, isNotNull);
      expect(await File(validPath!).readAsBytes(), pngBytes);
      expect(await cache.futureForRemoteCover(url('too-large')), isNull);
      expect(
        await cache.futureForRemoteCover(url('chunked-too-large')),
        isNull,
      );
      expect(await cache.futureForRemoteCover(url('invalid')), isNull);
      expect(
        directory
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.part')),
        isEmpty,
      );
    },
  );

  test('persistent remote cover survives cache service recreation', () async {
    final directory = await Directory.systemTemp.createTemp(
      'persistent_remote_cover_',
    );
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
      '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    var requests = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      request.response.add(pngBytes);
      await request.response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final url = 'http://${server.address.address}:${server.port}/cover.png';

    final first = CoverArtworkCacheService(
      libraryService: LibraryService(),
      persistentDirectory: () async => directory,
    );
    final firstPath = await first.futureForRemoteCover(url);
    await first.dispose();

    final restored = CoverArtworkCacheService(
      libraryService: LibraryService(),
      persistentDirectory: () async => directory,
    );
    addTearDown(restored.dispose);
    final restoredPath = await restored.futureForRemoteCover(url);

    expect(restoredPath, firstPath);
    expect(requests, 1);
  });

  test('stalled remote covers release a slot for the next request', () async {
    final directory = await Directory.systemTemp.createTemp(
      'remote_cover_timeout_',
    );
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
      '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    final firstFourStarted = Completer<void>();
    final fifthStarted = Completer<void>();
    server.listen((request) async {
      requests++;
      if (request.uri.path != '/4.png') {
        if (requests == 4) firstFourStarted.complete();
        request.response.headers.chunkedTransferEncoding = true;
        request.response.add(pngBytes.take(8).toList());
        await request.response.flush();
        return;
      }
      if (!fifthStarted.isCompleted) fifthStarted.complete();
      request.response.add(pngBytes);
      await request.response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      persistentDirectory: () async => directory,
      requestTimeout: const Duration(seconds: 1),
      downloadIdleTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(cache.dispose);
    final baseUrl = 'http://${server.address.address}:${server.port}';

    final futures = <Future<String?>>[
      for (var index = 0; index < 4; index++)
        cache.futureForRemoteCover('$baseUrl/$index.png'),
    ];
    await firstFourStarted.future.timeout(const Duration(seconds: 2));
    futures.add(cache.futureForRemoteCover('$baseUrl/4.png'));

    await fifthStarted.future.timeout(const Duration(seconds: 2));
    final results = await Future.wait(futures);
    expect(requests, 5);
    expect(results.take(4), everyElement(isNull));
    expect(results.last, isNotNull);
    expect(
      directory
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.part')),
      isEmpty,
    );
  });

  test('evicted remote cover is downloaded again', () async {
    final firstCover = await _temporaryCoverFile('remote_evicted_first');
    final replacementCover = await _temporaryCoverFile(
      'remote_evicted_replacement',
    );
    var downloads = 0;
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      remoteCoverDownloader: (_) async {
        downloads += 1;
        return downloads == 1 ? firstCover.path : replacementCover.path;
      },
    );
    const url = 'https://example.com/evicted-cover.jpg';

    expect(await cache.futureForRemoteCover(url), firstCover.path);
    await firstCover.delete();
    expect(await cache.futureForRemoteCover(url), firstCover.path);
    cache.reportArtworkReadFailure(firstCover.path);
    await _waitForCoverRepair(
      () => cache.resolvedForRemoteCover(url) == replacementCover.path,
    );
    expect(await cache.futureForRemoteCover(url), replacementCover.path);
    expect(downloads, 2);
    expect(cache.resolvedForRemoteCover(url), replacementCover.path);
  });

  test('cache trim target reserves ten percent for new writes', () {
    expect(applicationCacheTrimTargetBytes(100), 90);
    expect(applicationCacheTrimTargetBytes(1), 1);
  });

  test(
    'folder card cover is reused as the track cover for grouped audio',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_folder_selection_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final trackPath = '${directory.path}${Platform.pathSeparator}track.flac';
      final folderCover =
          '${directory.path}${Platform.pathSeparator}folder.jpg';
      await File(trackPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      final track = _track(path: trackPath, groupKey: directory.path);
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{trackPath: '/cache/track-cover.image'},
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..library.add(track),
        fileCacheGateway: gateway,
      );

      await cache.setFolderCoverSelection(directory.path, folderCover);

      expect(cache.resolvedForFolder(directory.path), folderCover);
      expect(await cache.futureForFolder(directory.path), folderCover);
      expect(await cache.futureForTrack(track), folderCover);
    },
  );

  test('changing folder card cover invalidates grouped track covers', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_folder_track_sync_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final trackPath = '${directory.path}${Platform.pathSeparator}track.flac';
    final firstCover = '${directory.path}${Platform.pathSeparator}first.jpg';
    final secondCover = '${directory.path}${Platform.pathSeparator}second.jpg';
    await File(trackPath).writeAsBytes(<int>[1]);
    await File(firstCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
    await File(secondCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
    final track = _track(path: trackPath, groupKey: directory.path);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService()..library.add(track),
      fileCacheGateway: _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{trackPath: '/cache/track-cover.image'},
      ),
    );

    await cache.setFolderCoverSelection(directory.path, firstCover);
    expect(await cache.futureForTrack(track), firstCover);
    expect(cache.resolvedForTrack(track), firstCover);

    await cache.setFolderCoverSelection(directory.path, secondCover);

    expect(cache.resolvedForTrack(track), secondCover);
    expect(await cache.futureForTrack(track), secondCover);
  });

  test('new folder cover replaces a cached empty result immediately', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_new_folder_cover_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cache = CoverArtworkCacheService(libraryService: LibraryService());

    expect(await cache.futureForFolder(directory.path), isNull);
    final previousGeneration = cache.generation;
    final folderCover = File(
      '${directory.path}${Platform.pathSeparator}downloaded.jpg',
    );
    await folderCover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

    await cache.setFolderCoverSelection(directory.path, folderCover.path);

    expect(cache.generation, greaterThan(previousGeneration));
    expect(cache.resolvedForFolder(directory.path), folderCover.path);
    expect(await cache.futureForFolder(directory.path), folderCover.path);
  });

  test(
    'newly saved content cover does not wait for directory discovery',
    () async {
      const folder =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork';
      const cover = '/cache/downloaded.image';
      const source =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork%2Fdownloaded.jpg';
      final details = _MemoryAudioDetailCacheService();
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        audioDetailCacheService: details,
        fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
      );
      final previousGeneration = cache.generation;

      await cache.setFolderCoverSelection(
        folder,
        cover,
        newlySaved: true,
        sourcePath: source,
      );

      expect(cache.generation, greaterThan(previousGeneration));
      expect(cache.resolvedForFolder(folder), cover);
      expect(
        await details.loadCardCoverSelection(
          AudioDetailTarget.libraryRootFolder(folder),
        ),
        (path: source, selected: true),
      );
    },
  );

  test('folder selection is restored independently from track data', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_folder_restore_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cover = File(
      '${directory.path}${Platform.pathSeparator}selected.jpg',
    );
    await cover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
    final repository = _MemoryTestPersistenceRepository();
    final trackPath = '${directory.path}${Platform.pathSeparator}track.flac';
    final track = _track(path: trackPath, groupKey: directory.path);
    final library = LibraryService()
      ..addWatchedFolder(directory.path)
      ..library.add(track);
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: <String, String>{trackPath: cover.path},
    );
    final first = CoverArtworkCacheService(
      libraryService: library,
      databaseRepository: repository,
      fileCacheGateway: gateway,
      persistentDirectory: () async => Directory('${directory.path}/support'),
    );
    addTearDown(first.dispose);
    await first.initialize();

    await first.setFolderCoverSelection(directory.path, cover.path);
    final restored = CoverArtworkCacheService(
      libraryService: library,
      databaseRepository: repository,
      fileCacheGateway: gateway,
      persistentDirectory: () async => Directory('${directory.path}/support'),
    );
    addTearDown(restored.dispose);
    await restored.initialize();

    expect(restored.resolvedForFolder(directory.path), cover.path);
    expect(restored.resolvedForTrack(track), cover.path);
    expect(restored.resolvedForPlaybackTrack(track), cover.path);
    expect(await restored.futureForFolder(directory.path), cover.path);
    expect(await restored.futureForTrack(track), cover.path);
    expect(await restored.futureForPlaybackTrack(track), cover.path);
  });

  test(
    'stale folder selection falls back to selected audio detail cover',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_selected_detail_restore_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final cover = File(
        '${directory.path}${Platform.pathSeparator}restored.jpg',
      );
      await cover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      final track = _track(
        path: '${directory.path}${Platform.pathSeparator}track.flac',
        groupKey: directory.path,
      );
      final repository = _MemoryTestPersistenceRepository();
      await repository.saveAppSetting(
        'folder_cover_selections_v1',
        json.encode(<String, String>{
          directory.path: '${directory.path}${Platform.pathSeparator}stale.jpg',
        }),
      );
      final details = _MemoryAudioDetailCacheService();
      await details.saveCardCoverPath(
        AudioDetailTarget.libraryRootFolder(directory.path),
        cover.path,
        selected: true,
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..library.add(track),
        databaseRepository: repository,
        audioDetailCacheService: details,
        fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
      );

      expect(await cache.futureForTrack(track), cover.path);
      expect(await cache.futureForFolder(directory.path), cover.path);
    },
  );

  test('manual folder selection keeps the persisted portable path', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_portable_selection_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final source = await _temporaryCoverFile('external_manual_selection');
    final portable = File(
      '${directory.path}${Platform.pathSeparator}portable.jpg',
    );
    await portable.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
    final track = _track(
      path: '${directory.path}${Platform.pathSeparator}track.flac',
      groupKey: directory.path,
    );
    final details = _MemoryAudioDetailCacheService(
      persistedPathOverride: portable.path,
    );
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService()..library.add(track),
      audioDetailCacheService: details,
      fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
    );

    expect(
      await cache.setFolderCoverSelection(
        directory.path,
        source.path,
        newlySaved: true,
      ),
      portable.path,
    );
    expect(await cache.futureForTrack(track), portable.path);
    expect(
      await details.loadCardCoverSelection(
        AudioDetailTarget.libraryRootFolder(directory.path),
      ),
      (path: portable.path, selected: true),
    );
  });

  test('child folder covers never access audio detail JSON state', () async {
    const libraryRoot =
        'content://com.android.externalstorage.documents/tree/primary%3ALibrary';
    const workRoot = '$libraryRoot::Work';
    const childFolder = '$workRoot/音声';
    const childCover = 'content://covers/child.jpg';
    final details = _MemoryAudioDetailCacheService();
    final library = LibraryService()
      ..watchedLibraries.add(libraryRoot)
      ..library.add(
        _track(path: '$libraryRoot/document/track.wav', groupKey: childFolder),
      );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      audioDetailCacheService: details,
      fileCacheGateway: _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
        discoveredImages: (_) async => const <CoverImageReference>[
          CoverImageReference(displayPath: childCover, sourcePath: childCover),
        ],
      ),
    );

    expect(await cache.futureForFolder(childFolder), childCover);
    expect(
      await cache.setFolderCoverSelection(
        childFolder,
        childCover,
        newlySaved: true,
      ),
      childCover,
    );
    expect(details.loadedTargets, isEmpty);
    expect(details.savedTargets, isEmpty);
  });

  test(
    'folder image selection persists its source URI instead of cache path',
    () async {
      const folder =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork';
      const source =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork%2Fimages%2Fcover.png';
      final cachedCover = await _temporaryCoverFile('source_uri_selection');
      final details = _MemoryAudioDetailCacheService();
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        audioDetailCacheService: details,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const <String, String>{},
          discoveredImages: (_) async => <CoverImageReference>[
            CoverImageReference(
              displayPath: cachedCover.path,
              sourcePath: source,
            ),
          ],
        ),
      );

      expect(
        await cache.setFolderCoverSelection(folder, cachedCover.path),
        cachedCover.path,
      );
      expect(
        await cache.setFolderCoverSelection(folder, source),
        cachedCover.path,
      );
      expect(
        await cache.setFolderCoverSelection(folder, '$source.invalid'),
        isNull,
      );
      expect(
        await details.loadCardCoverSelection(
          AudioDetailTarget.libraryRootFolder(folder),
        ),
        (path: source, selected: true),
      );
    },
  );

  test(
    'persisted source URI resolves to a fresh display cache on re-import',
    () async {
      const folder =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork';
      const source =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
          'document/primary%3AMusic%2FWork%2Fimages%2Fcover.png';
      final freshCache = await _temporaryCoverFile('source_uri_restore');
      final target = AudioDetailTarget.libraryRootFolder(folder);
      final details = _MemoryAudioDetailCacheService()
        ..seedCardCover(target, source, selected: true);
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        audioDetailCacheService: details,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const <String, String>{},
          discoveredImages: (_) async => <CoverImageReference>[
            CoverImageReference(
              displayPath: freshCache.path,
              sourcePath: source,
            ),
          ],
        ),
      );

      expect(await cache.futureForFolder(folder), freshCache.path);
      expect(cache.resolvedForFolder(folder), freshCache.path);
      expect(await details.loadCardCoverSelection(target), (
        path: source,
        selected: true,
      ));
    },
  );

  test('resolved folder card cover is reused from the persisted index', () async {
    const root =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA';
    const trackPath = '$root/01.mp3';
    const coverPath = 'content://covers/work-a.jpg';
    final details = _MemoryAudioDetailCacheService();
    final library = LibraryService()
      ..library.add(_track(path: trackPath, groupKey: root))
      ..tracksByGroup[root] = <MusicTrack>[
        _track(path: trackPath, groupKey: root),
      ];
    final firstGateway = _FakeFileCachePlatformGateway(
      coversByPath: const <String, String>{trackPath: coverPath},
    );
    final first = CoverArtworkCacheService(
      libraryService: library,
      audioDetailCacheService: details,
      fileCacheGateway: firstGateway,
    );

    expect(await first.futureForFolder(root), coverPath);
    expect(
      (await details.loadCardCoverSelection(
        AudioDetailTarget.libraryRootFolder(root),
      )).path,
      coverPath,
    );

    final restoredGateway = _FakeFileCachePlatformGateway(
      coversByPath: const <String, String>{},
    );
    final restored = CoverArtworkCacheService(
      libraryService: library,
      audioDetailCacheService: details,
      fileCacheGateway: restoredGateway,
    );

    expect(await restored.futureForFolder(root), coverPath);
    expect(restoredGateway.resolveTrackCoverPaths, isEmpty);
  });

  test('content folder cover tries later tracks when the first misses', () async {
    const root =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA';
    final library = LibraryService()
      ..library.addAll(<MusicTrack>[
        MusicTrack(
          path:
              'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA/01.mp3',
          displayName: '01',
          groupKey: root,
          groupTitle: 'Work A',
          groupSubtitle: 'Work A',
          isSingle: false,
        ),
        MusicTrack(
          path:
              'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA/02.mp3',
          displayName: '02',
          groupKey: root,
          groupTitle: 'Work A',
          groupSubtitle: 'Work A',
          isSingle: false,
        ),
      ]);
    library.tracksByGroup[root] = List<MusicTrack>.from(library.library);
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: const <String, String>{
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA/02.mp3':
            'content://covers/work-a.jpg',
      },
    );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForFolder(root), 'content://covers/work-a.jpg');
    expect(gateway.resolveTrackCoverPaths, <String>[
      'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA/01.mp3',
      'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA/02.mp3',
    ]);
  });

  test(
    'filesystem folder cover tries later tracks when the first misses',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_embedded_test_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final firstPath = '${directory.path}${Platform.pathSeparator}01.mp3';
      final secondPath = '${directory.path}${Platform.pathSeparator}02.mp3';
      await File(firstPath).writeAsBytes(<int>[1]);
      await File(secondPath).writeAsBytes(<int>[2]);

      final library = LibraryService()
        ..library.addAll(<MusicTrack>[
          _track(path: firstPath, groupKey: directory.path),
          _track(path: secondPath, groupKey: directory.path),
        ]);
      library.tracksByGroup[directory.path] = List<MusicTrack>.from(
        library.library,
      );
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{secondPath: '/cache/02-cover.image'},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );

      expect(
        await cache.futureForFolder(directory.path),
        '/cache/02-cover.image',
      );
      expect(gateway.resolveTrackCoverPaths, <String>[firstPath, secondPath]);
    },
  );

  test('folder card cover stops after the first embedded cover hit', () async {
    final library = LibraryService();
    final tracks = List<MusicTrack>.generate(
      3,
      (index) => _track(path: '/work/0$index.flac', groupKey: '/work'),
    );
    library
      ..library.addAll(tracks)
      ..tracksByGroup['/work'] = tracks;
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: <String, String>{tracks.first.path: '/cache/first.image'},
    );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForFolder('/work'), '/cache/first.image');
    expect(gateway.resolveTrackCoverPaths, <String>[tracks.first.path]);
  });

  test('folder image avoids embedded cover lookups', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_preferred_folder_image_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cover = File('${directory.path}${Platform.pathSeparator}cover.jpg');
    await cover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
    final track = _track(
      path: '${directory.path}${Platform.pathSeparator}audio.flac',
      groupKey: directory.path,
    );
    final library = LibraryService()
      ..library.add(track)
      ..tracksByGroup[directory.path] = <MusicTrack>[track];
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: <String, String>{track.path: '/cache/unused.image'},
    );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForFolder(directory.path), cover.path);
    expect(gateway.resolveTrackCoverPaths, isEmpty);
  });

  test('folder card embedded-cover lookup stays in its work tree', () async {
    const root =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::Work';
    const subfolder = '$root/Sub';
    const sibling =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::Other';
    final rootTrack = _track(path: '$root/01.flac', groupKey: root);
    final subfolderTrack = _track(
      path: '$subfolder/02.flac',
      groupKey: subfolder,
    );
    final siblingTrack = _track(
      path: '$sibling/ignored.flac',
      groupKey: sibling,
    );
    final library = LibraryService()
      ..library.addAll(<MusicTrack>[siblingTrack, subfolderTrack, rootTrack])
      ..tracksByGroup[root] = <MusicTrack>[rootTrack]
      ..tracksByGroup[subfolder] = <MusicTrack>[subfolderTrack]
      ..tracksByGroup[sibling] = <MusicTrack>[siblingTrack];
    final gateway = _FakeFileCachePlatformGateway(coversByPath: const {});
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForFolder(root), isNull);
    expect(gateway.resolveTrackCoverPaths, <String>[
      subfolderTrack.path,
      rootTrack.path,
    ]);
  });

  test(
    'standalone audio track ignores folder image and uses its own embedded cover',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_single_audio_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final trackPath = '${directory.path}${Platform.pathSeparator}voice.mp3';
      final folderCover = '${directory.path}${Platform.pathSeparator}cover.jpg';
      await File(trackPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(
          _track(path: trackPath, groupKey: '__single_files__', isSingle: true),
        );
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{trackPath: '/cache/voice-cover.image'},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );

      expect(
        await cache.futureForTrack(library.library.single),
        '/cache/voice-cover.image',
      );
      expect(gateway.resolveTrackCoverPaths, <String>[trackPath]);
    },
  );

  test('standalone audio track does not fall back to folder cover', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_single_audio_miss_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final trackPath = '${directory.path}${Platform.pathSeparator}voice.mp3';
    final folderCover = '${directory.path}${Platform.pathSeparator}cover.jpg';
    await File(trackPath).writeAsBytes(<int>[1]);
    await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

    final library = LibraryService()
      ..addWatchedFolder(directory.path)
      ..library.add(
        _track(path: trackPath, groupKey: '__single_files__', isSingle: true),
      );
    final gateway = _FakeFileCachePlatformGateway(coversByPath: const {});
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForTrack(library.library.single), isNull);
    expect(await cache.futureForPlaybackTrack(library.library.single), isNull);
    expect(gateway.resolveTrackCoverPaths, <String>[trackPath]);
  });

  test(
    'unknown playback track does not infer a folder cover from its path',
    () async {
      final cache = CoverArtworkCacheService(libraryService: LibraryService());

      expect(
        await cache.futureForPlaybackTrack(
          null,
          trackPath: 'C:/library/work/unknown.flac',
        ),
        isNull,
      );
    },
  );

  test(
    'folder audio track and playback covers follow the selected folder cover',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_playback_folder_fallback_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final trackPath = '${directory.path}${Platform.pathSeparator}voice.flac';
      final folderCover = '${directory.path}${Platform.pathSeparator}cover.jpg';
      await File(trackPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final track = _track(path: trackPath, groupKey: directory.path);
      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(track);
      final gateway = _FakeFileCachePlatformGateway(coversByPath: const {});
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
      );

      await cache.setFolderCoverSelection(directory.path, folderCover);

      expect(await cache.futureForTrack(track), folderCover);
      expect(cache.resolvedForTrack(track), folderCover);
      final firstPlaybackFuture = cache.futureForPlaybackTrack(track);
      final secondPlaybackFuture = cache.futureForPlaybackTrack(track);
      expect(identical(firstPlaybackFuture, secondPlaybackFuture), isTrue);
      expect(await firstPlaybackFuture, folderCover);
      expect(
        identical(firstPlaybackFuture, cache.futureForPlaybackTrack(track)),
        isTrue,
      );
      expect(cache.resolvedForPlaybackTrack(track), folderCover);
      expect(cache.resolvedForTrack(track), folderCover);

      cache.invalidateFolder(directory.path);
      expect(
        identical(firstPlaybackFuture, cache.futureForPlaybackTrack(track)),
        isFalse,
      );
    },
  );

  test(
    'embedded audio preference falls back to the selected folder cover',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_embedded_preference_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final trackPath = '${directory.path}${Platform.pathSeparator}voice.flac';
      final folderCover = '${directory.path}${Platform.pathSeparator}cover.jpg';
      const embeddedCover = '/cache/voice-embedded.image';
      await File(trackPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final track = _track(path: trackPath, groupKey: directory.path);
      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(track);
      var preferEmbedded = true;
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{trackPath: embeddedCover},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => preferEmbedded,
      );

      await cache.setFolderCoverSelection(directory.path, folderCover);

      expect(await cache.futureForTrack(track), embeddedCover);
      expect(await cache.futureForPlaybackTrack(track), embeddedCover);
      expect(cache.resolvedForPlaybackTrack(track), embeddedCover);

      preferEmbedded = false;
      cache.invalidateAll();

      expect(await cache.futureForPlaybackTrack(track), folderCover);

      preferEmbedded = true;
      gateway.coversByPath.clear();
      cache.invalidateAll();

      expect(cache.resolvedForTrack(track), folderCover);
      expect(cache.resolvedForPlaybackTrack(track), folderCover);
      expect(await cache.futureForTrack(track), folderCover);
      expect(await cache.futureForPlaybackTrack(track), folderCover);
    },
  );

  test(
    'embedded audio preference falls back to parent folder cover selection for nested disc tracks without embedded artwork',
    () async {
      final rootDir = await Directory.systemTemp.createTemp(
        'cover_cache_nested_fallback_',
      );
      addTearDown(() async {
        if (await rootDir.exists()) await rootDir.delete(recursive: true);
      });
      final albumDir = Directory(
        '${rootDir.path}${Platform.pathSeparator}Album',
      );
      final discDir = Directory(
        '${albumDir.path}${Platform.pathSeparator}Disc 1',
      );
      await discDir.create(recursive: true);

      final trackPath = '${discDir.path}${Platform.pathSeparator}01.flac';
      final albumCover = '${albumDir.path}${Platform.pathSeparator}cover.jpg';
      await File(trackPath).writeAsBytes(<int>[1]);
      await File(albumCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final track = _track(path: trackPath, groupKey: albumDir.path);
      final library = LibraryService()
        ..addWatchedFolder(rootDir.path)
        ..library.add(track);
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => true,
      );

      await cache.setFolderCoverSelection(albumDir.path, albumCover);

      expect(cache.resolvedForTrack(track), albumCover);
      expect(cache.resolvedForPlaybackTrack(track), albumCover);
      expect(await cache.futureForTrack(track), albumCover);
      expect(await cache.futureForPlaybackTrack(track), albumCover);
    },
  );

  test('PathMatcher.parentPath handles Android SAF content URIs', () {
    expect(
      PathMatcher.parentPath(
        'content://media/tree/primary%3AMusic::Artist/Album/01.flac',
      ),
      'content://media/tree/primary%3AMusic::Artist/Album',
    );
    expect(
      PathMatcher.parentPath(
        'content://media/tree/primary%3AMusic::Artist/Album',
      ),
      'content://media/tree/primary%3AMusic::Artist',
    );
    expect(
      PathMatcher.parentPath('content://media/tree/primary%3AMusic::Artist'),
      'content://media/tree/primary%3AMusic',
    );
    expect(
      PathMatcher.parentPath('content://media/tree/primary%3AMusic'),
      isNull,
    );
    expect(
      PathMatcher.parentPath(
        'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2FArtist%2FAlbum%2F01.flac',
      ),
      'content://com.android.externalstorage.documents/tree/primary%3AMusic::Artist/Album',
    );
  });

  test(
    'embedded audio preference falls back to selected folder cover for Android SAF content URI tracks without embedded artwork',
    () async {
      const treeUri =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic';
      const folderUri = '$treeUri::Artist/Album';
      const trackPath =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2FArtist%2FAlbum%2F01.flac';
      const selectedCoverSource = '$folderUri/cover.jpg';
      final tempFile = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}saf_cover_${DateTime.now().microsecondsSinceEpoch}.jpg',
      );
      await tempFile.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      addTearDown(() async {
        if (await tempFile.exists()) await tempFile.delete();
      });

      final track = _track(path: trackPath, groupKey: folderUri);
      final library = LibraryService()
        ..addWatchedFolder(treeUri)
        ..library.add(track)
        ..tracksByGroup[folderUri] = <MusicTrack>[track];

      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
        discoveredImages: (path) async => <CoverImageReference>[
          CoverImageReference(
            displayPath: tempFile.path,
            sourcePath: selectedCoverSource,
          ),
        ],
      );

      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => true,
      );

      await cache.setFolderCoverSelection(
        folderUri,
        tempFile.path,
        sourcePath: selectedCoverSource,
      );

      expect(cache.resolvedForTrack(track), tempFile.path);
      expect(cache.resolvedForPlaybackTrack(track), tempFile.path);
      expect(await cache.futureForTrack(track), tempFile.path);
      expect(await cache.futureForPlaybackTrack(track), tempFile.path);
    },
  );

  test(
    'imported video cover follows own-cover preference for its parent folder',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_video_preference_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final folder = await Directory(
        '${directory.path}${Platform.pathSeparator}clips',
      ).create();
      final videoPath = '${folder.path}${Platform.pathSeparator}video.mp4';
      final folderCover = '${folder.path}${Platform.pathSeparator}cover.jpg';
      const videoFrame = '/cache/video-frame.image';
      await File(videoPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final track = _track(
        path: videoPath,
        groupKey: '__single_files__',
        isSingle: true,
        isVideo: true,
      );
      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(track);
      var preferEmbedded = true;
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{videoPath: '/cache/audio-cover.image'},
        videoFramesByPath: <String, String>{videoPath: videoFrame},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => preferEmbedded,
      );

      await cache.setFolderCoverSelection(folder.path, folderCover);

      expect(await cache.futureForTrack(track), videoFrame);
      expect(await cache.futureForPlaybackTrack(track), videoFrame);
      expect(cache.resolvedForTrack(track), videoFrame);
      expect(cache.resolvedForPlaybackTrack(track), videoFrame);
      expect(gateway.resolveTrackCoverPaths, isEmpty);

      preferEmbedded = false;
      cache.invalidateAll();

      expect(cache.resolvedForTrack(track), folderCover);
      expect(cache.resolvedForPlaybackTrack(track), folderCover);
      expect(await cache.futureForTrack(track), folderCover);
      expect(await cache.futureForPlaybackTrack(track), folderCover);
      expect(cache.resolvedForTrack(track), folderCover);
      expect(cache.resolvedForPlaybackTrack(track), folderCover);

      preferEmbedded = true;
      cache.invalidateAll();

      expect(await cache.futureForTrack(track), videoFrame);
      expect(await cache.futureForPlaybackTrack(track), videoFrame);
    },
  );

  test(
    'in-flight video frame cannot replace selected folder cover after preference changes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_video_race_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final videoPath = '${directory.path}${Platform.pathSeparator}video.mp4';
      final folderCover = '${directory.path}${Platform.pathSeparator}cover.jpg';
      await File(videoPath).writeAsBytes(<int>[1]);
      await File(folderCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      final frame = Completer<String?>();
      final frameRequested = Completer<void>();
      final track = _track(
        path: videoPath,
        groupKey: directory.path,
        isVideo: true,
      );
      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(track);
      var preferEmbedded = true;
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const {},
          resolveVideoFrameHandler: (_) {
            frameRequested.complete();
            return frame.future;
          },
        ),
        preferEmbeddedCover: () => preferEmbedded,
      );
      await cache.setFolderCoverSelection(
        directory.path,
        folderCover,
        newlySaved: true,
      );

      final oldFuture = cache.futureForPlaybackTrack(track);
      await frameRequested.future;
      preferEmbedded = false;
      cache.invalidateAll();
      expect(await cache.futureForPlaybackTrack(track), folderCover);

      frame.complete('/cache/video-frame.image');
      expect(await oldFuture, folderCover);
      expect(cache.resolvedForTrack(track), folderCover);
      expect(cache.resolvedForPlaybackTrack(track), folderCover);
      expect(await cache.futureForPlaybackTrack(track), folderCover);
    },
  );

  test(
    'selected folder cover is used for video only when its frame is unavailable',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_video_frame_folder_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final videoPath = '${directory.path}${Platform.pathSeparator}video.mp4';
      final frameCover =
          '${directory.path}${Platform.pathSeparator}selected_frame.jpg';
      await File(videoPath).writeAsBytes(<int>[1]);
      await File(frameCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

      final track = _track(
        path: videoPath,
        groupKey: directory.path,
        isVideo: true,
      );
      final library = LibraryService()
        ..addWatchedFolder(directory.path)
        ..library.add(track);
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const {},
        videoFramesByPath: {videoPath: '/cache/default_frame.jpg'},
      );
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => true,
      );

      await cache.setFolderCoverSelection(directory.path, frameCover);

      expect(await cache.futureForFolder(directory.path), frameCover);
      expect(await cache.futureForTrack(track), '/cache/default_frame.jpg');
      expect(cache.resolvedForTrack(track), '/cache/default_frame.jpg');
      expect(
        await cache.futureForPlaybackTrack(track),
        '/cache/default_frame.jpg',
      );
      expect(cache.resolvedForPlaybackTrack(track), '/cache/default_frame.jpg');

      gateway.videoFramesByPath.clear();
      cache.invalidateAll();
      expect(await cache.futureForTrack(track), frameCover);
      expect(await cache.futureForPlaybackTrack(track), frameCover);
      expect(cache.resolvedForPlaybackTrack(track), frameCover);
    },
  );

  test(
    'embedded audio preference falls back to the normal group cover lookup',
    () async {
      const trackPath = '/work/voice.flac';
      const groupCover = '/cache/group-cover.image';
      final track = _track(path: trackPath, groupKey: '/work');
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
        resolveTrackCoverHandler: (path, groupKey) async =>
            groupKey == null ? null : groupCover,
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..library.add(track),
        fileCacheGateway: gateway,
        preferEmbeddedCover: () => true,
      );

      expect(await cache.futureForTrack(track), groupCover);
      expect(gateway.resolveTrackCoverGroupKeys, <String?>[null, '/work']);
    },
  );

  test('tracks in one folder keep separate embedded cover caches', () async {
    final library = LibraryService();
    final first = _track(path: '/work/01.flac', groupKey: '/work');
    final second = _track(path: '/work/02.flac', groupKey: '/work');
    library.library.addAll(<MusicTrack>[first, second]);
    final gateway = _FakeFileCachePlatformGateway(
      coversByPath: const <String, String>{
        '/work/01.flac': '/cache/01.image',
        '/work/02.flac': '/cache/02.image',
      },
    );
    final cache = CoverArtworkCacheService(
      libraryService: library,
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForTrack(first), '/cache/01.image');
    expect(await cache.futureForTrack(second), '/cache/02.image');
    expect(cache.resolvedForTrack(first), '/cache/01.image');
    expect(cache.resolvedForTrack(second), '/cache/02.image');
  });

  test(
    'playlist tracks use the same preferred cover as their work card',
    () async {
      final library = LibraryService();
      final first = _track(path: '/work/01.flac', groupKey: '/work');
      final second = _track(path: '/work/02.flac', groupKey: '/work');
      library
        ..library.addAll(<MusicTrack>[first, second])
        ..tracksByGroup['/work'] = <MusicTrack>[first, second];
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const <String, String>{
            '/work/01.flac': '/cache/work.image',
            '/work/02.flac': '/cache/second.image',
          },
        ),
      );

      expect(await cache.futureForTrack(second), '/cache/second.image');
      expect(await cache.futureForFolder('/work'), '/cache/work.image');
      expect(await cache.futureForPlaybackTrack(second), '/cache/work.image');
      expect(cache.resolvedForPlaybackTrack(second), '/cache/work.image');
    },
  );

  test(
    'folder detail candidates include every image audio cover and video frame',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_detail_candidates_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final nested = Directory(
        '${directory.path}${Platform.pathSeparator}nested',
      );
      await nested.create();
      final firstImage =
          '${directory.path}${Platform.pathSeparator}01-cover.jpg';
      final secondImage = '${nested.path}${Platform.pathSeparator}02-cover.png';
      await File(firstImage).writeAsBytes(<int>[1]);
      await File(secondImage).writeAsBytes(<int>[2]);

      final library = LibraryService();
      final audioPath = '${directory.path}${Platform.pathSeparator}audio.flac';
      final videoPath = '${nested.path}${Platform.pathSeparator}video.mp4';
      final audio = _track(path: audioPath, groupKey: directory.path);
      final video = _track(
        path: videoPath,
        groupKey: nested.path,
        isVideo: true,
      );
      library.library.addAll(<MusicTrack>[audio, video]);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: <String, String>{audioPath: '/cache/audio.image'},
          videoFramesByPath: <String, String>{videoPath: '/cache/video.image'},
        ),
      );

      expect(
        await cache.discoverCoverCandidatesInFolder(directory.path),
        <String>[
          firstImage,
          secondImage,
          '/cache/audio.image',
          '/cache/video.image',
        ],
      );
      expect(
        await cache.discoverCoverCandidatesInFolder(
          directory.path,
          includeVideoFrames: false,
        ),
        <String>[firstImage, secondImage, '/cache/audio.image'],
      );
      expect(
        await cache.discoverCoverCandidatesInFolder(
          directory.path,
          includeVideoFrames: false,
          includeEmbeddedCovers: false,
        ),
        <String>[firstImage, secondImage],
      );
    },
  );

  test(
    'video cover candidates reuse durable frames after service recreation',
    () async {
      final directory = await createTempTestDir('video_cover_reuse_');
      final support = Directory('${directory.path}/support');
      final bridge = File('${directory.path}/frame.image');
      await bridge.writeAsBytes(<int>[1, 2, 3]);
      final track = _track(
        path: '${directory.path}/work/video.mp4',
        groupKey: '${directory.path}/work',
        isVideo: true,
      );
      final library = LibraryService()..library.add(track);
      final first = CoverArtworkCacheService(
        libraryService: library,
        persistentDirectory: () async => support,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const {},
          videoFramesByPath: {track.path: bridge.path},
        ),
      );
      addTearDown(first.dispose);
      await first.initialize();
      final covers = await first.discoverCoverCandidatesInFolder(
        track.groupKey,
      );
      expect(covers, hasLength(1));
      await bridge.delete();

      final restored = CoverArtworkCacheService(
        libraryService: library,
        persistentDirectory: () async => support,
        fileCacheGateway: _FakeFileCachePlatformGateway(coversByPath: const {}),
      );
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(
        await restored.discoverCoverCandidatesInFolder(track.groupKey),
        covers,
      );
    },
  );

  test(
    'video frame remains selectable after the bridge file is touched',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'video_frame_selection_',
      );
      final supportDirectory = Directory('${directory.path}/support');
      final temporaryDirectory = Directory('${directory.path}/temporary');
      await supportDirectory.create();
      await temporaryDirectory.create();
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final videoPath = '${directory.path}/work.mp4';
      final bridge = File('${temporaryDirectory.path}/video-frame.image');
      await File(videoPath).writeAsBytes(<int>[1]);
      await bridge.writeAsBytes(<int>[1, 2, 3]);
      final track = _track(
        path: videoPath,
        groupKey: directory.path,
        isVideo: true,
      );
      final library = LibraryService()..library.add(track);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: const <String, String>{},
          videoFramesByPath: <String, String>{videoPath: bridge.path},
        ),
        persistentDirectory: () async => supportDirectory,
        temporaryDirectory: () async => temporaryDirectory,
      );
      addTearDown(cache.dispose);
      await cache.initialize();

      final candidates = await cache.discoverCoverCandidatesInFolder(
        directory.path,
      );
      final generatedCover = candidates.single;
      await bridge.setLastModified(DateTime(2030));

      expect(
        await cache.setFolderCoverSelection(directory.path, generatedCover),
        generatedCover,
      );
      expect(cache.resolvedForFolder(directory.path), generatedCover);
    },
  );

  test(
    'folder detail cover resolution uses four workers and keeps track order',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_candidate_concurrency_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final tracks = <MusicTrack>[
        for (var index = 0; index < 10; index++)
          _track(
            path: '${directory.path}${Platform.pathSeparator}$index.flac',
            groupKey: directory.path,
          ),
      ];
      var active = 0;
      var peak = 0;
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
        resolveTrackCoverHandler: (trackPath, _) async {
          active++;
          if (active > peak) peak = active;
          final index = int.parse(
            trackPath.split(Platform.pathSeparator).last.split('.').first,
          );
          await Future<void>.delayed(
            Duration(milliseconds: (4 - index % 4) * 5),
          );
          active--;
          return index == 7 ? '/cache/3.image' : '/cache/$index.image';
        },
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..library.addAll(tracks),
        fileCacheGateway: gateway,
      );

      expect(
        await cache.discoverCoverCandidatesInFolder(directory.path),
        <String>[
          for (var index = 0; index < 10; index++)
            if (index != 7) '/cache/$index.image',
        ],
      );
      expect(peak, 4);
    },
  );

  test(
    'large folder cover lookups reuse path and group ranges in catalog order',
    () async {
      const windowsScope = r'c:\work\first';
      const safRoot = 'content://provider/tree/primary%3A';
      const safScope = '$safRoot::Second';
      final grouped = _track(
        path: r'C:\Elsewhere\two.flac',
        groupKey: r' C:\Work\First\Disc ',
      );
      final nested = _track(
        path: r'C:\Work\First\nested\one.flac',
        groupKey: r'C:\Elsewhere',
      );
      final second = _track(
        path: '$safRoot/document/primary%3ASecond%2Fthree.flac',
        groupKey: '$safRoot::Elsewhere',
      );
      final tracks = _CountingTrackList([
        grouped,
        for (var index = 0; index < 520; index++)
          _track(
            path: 'C:/Work/FirstSibling/$index.flac',
            groupKey: 'C:/Work/FirstSibling',
          ),
        second,
        nested,
      ]);
      final library = LibraryService()..library = tracks;
      addTearDown(library.dispose);
      final gateway = _FakeFileCachePlatformGateway(coversByPath: {});
      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: gateway,
        filesystemImageScanner: (_, _) async => [],
      );
      addTearDown(cache.dispose);

      await cache.discoverCoverCandidatesInFolder(windowsScope);
      expect(gateway.resolveTrackCoverPaths, [grouped.path, nested.path]);

      tracks.reads = 0;
      await cache.discoverCoverCandidatesInFolder(safScope);
      expect(gateway.resolveTrackCoverPaths.last, second.path);
      expect(tracks.reads, lessThan(8));

      gateway.resolveTrackCoverPaths.clear();
      expect(await cache.futureForFolder(r'C:\Work'), isNull);
      expect(gateway.resolveTrackCoverPaths, [tracks[1].path, tracks[2].path]);

      const moved = '$safRoot/document/primary%3AThird%2Fthree.flac';
      tracks[521] = _track(path: moved, groupKey: second.groupKey);
      library.markStructureChanged();
      await cache.discoverCoverCandidatesInFolder('$safRoot::Third');
      expect(gateway.resolveTrackCoverPaths.last, moved);
    },
  );

  test(
    'folder detail audio candidates do not repeat the content folder image',
    () async {
      const root =
          'content://com.android.externalstorage.documents/tree/primary%3AMusic::WorkA';
      final tracks = <MusicTrack>[
        _track(path: '$root/01.mp3', groupKey: root),
        _track(path: '$root/02.mp3', groupKey: root),
      ];
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{
          tracks.first.path: '/cache/embedded-01.image',
          tracks.last.path: '/cache/embedded-02.image',
        },
      );
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService()..library.addAll(tracks),
        fileCacheGateway: gateway,
      );

      expect(await cache.discoverCoverCandidatesInFolder(root), <String>[
        '/cache/embedded-01.image',
        '/cache/embedded-02.image',
      ]);
      expect(gateway.resolveTrackCoverGroupKeys, <String?>[null, null]);
    },
  );

  test(
    'folder detail candidates keep the selected cover without repeating its content',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_selected_candidate_',
      );
      final portableDirectory = await Directory.systemTemp.createTemp(
        'cover_cache_selected_portable_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
        if (await portableDirectory.exists()) {
          await portableDirectory.delete(recursive: true);
        }
      });
      final discoveredCover = File(
        '${directory.path}${Platform.pathSeparator}embedded.jpg',
      );
      final selectedCover = File(
        '${portableDirectory.path}${Platform.pathSeparator}persisted.png',
      );
      await discoveredCover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      await selectedCover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      final cache = CoverArtworkCacheService(libraryService: LibraryService());

      expect(
        await cache.discoverCoverCandidatesInFolder(directory.path),
        <String>[discoveredCover.path],
      );
      expect(
        await cache.discoverCoverCandidatesInFolder(
          directory.path,
          selectedCoverPath: selectedCover.path,
        ),
        <String>[selectedCover.path],
      );
    },
  );

  test(
    'folder detail candidates deduplicate multiple audio files with identical embedded covers and against folder images',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cover_cache_embedded_dedup_',
      );
      final supportDirectory = Directory('${directory.path}/support');
      final temporaryDirectory = Directory('${directory.path}/temporary');
      await supportDirectory.create();
      await temporaryDirectory.create();
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });

      final folderCover = File(
        '${directory.path}${Platform.pathSeparator}cover.jpg',
      );
      await folderCover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9, 0x01]);

      final audio1 = '${directory.path}${Platform.pathSeparator}01.flac';
      final audio2 = '${directory.path}${Platform.pathSeparator}02.flac';
      final audio3 = '${directory.path}${Platform.pathSeparator}03.flac';
      final audio4 = '${directory.path}${Platform.pathSeparator}04.flac';

      final matchingBridge = File('${temporaryDirectory.path}/matching.image');
      await matchingBridge.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9, 0x01]);

      final distinctBridge = File('${temporaryDirectory.path}/distinct.image');
      await distinctBridge.writeAsBytes(<int>[0x89, 0x50, 0x4e, 0x47, 0x02]);

      final library = LibraryService();
      final t1 = _track(path: audio1, groupKey: directory.path);
      final t2 = _track(path: audio2, groupKey: directory.path);
      final t3 = _track(path: audio3, groupKey: directory.path);
      final t4 = _track(path: audio4, groupKey: directory.path);
      library.library.addAll(<MusicTrack>[t1, t2, t3, t4]);

      final cache = CoverArtworkCacheService(
        libraryService: library,
        fileCacheGateway: _FakeFileCachePlatformGateway(
          coversByPath: <String, String>{
            audio1: matchingBridge.path,
            audio2: matchingBridge.path,
            audio3: distinctBridge.path,
            audio4: distinctBridge.path,
          },
        ),
        persistentDirectory: () async => supportDirectory,
        temporaryDirectory: () async => temporaryDirectory,
      );
      addTearDown(cache.dispose);
      await cache.initialize();

      final candidates = await cache.discoverCoverCandidatesInFolder(
        directory.path,
      );
      expect(candidates.length, 2);
      expect(candidates.first, folderCover.path);
    },
  );

  test('stored cover cache path is used before platform lookup', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_stored_track_cover_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final trackPath = '${directory.path}${Platform.pathSeparator}voice.mp3';
    final cachedCover =
        '${directory.path}${Platform.pathSeparator}embedded.image';
    await File(trackPath).writeAsBytes(<int>[1]);
    await File(cachedCover).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

    final track = _track(
      path: trackPath,
      groupKey: '__single_files__',
      isSingle: true,
      coverCachePath: cachedCover,
    );
    final gateway = _FakeFileCachePlatformGateway(coversByPath: const {});
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService()..library.add(track),
      fileCacheGateway: gateway,
    );

    expect(await cache.futureForTrack(track), cachedCover);
    expect(gateway.resolveTrackCoverPaths, isEmpty);
  });

  test('new folder image resolves after folder cache invalidation', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cover_cache_miss_test_',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final cache = CoverArtworkCacheService(libraryService: LibraryService());

    expect(await cache.futureForFolder(directory.path), isNull);
    final cover = File('${directory.path}${Platform.pathSeparator}cover.jpg');
    await cover.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);

    expect(await cache.futureForFolder(directory.path), isNull);
    cache.invalidateFolder(directory.path);
    expect(await cache.futureForFolder(directory.path), cover.path);
  });

  test('resolved track cover cache trims old non-active entries', () async {
    final tracks = List<MusicTrack>.generate(
      601,
      (index) =>
          _track(path: '/library/track_$index.flac', groupKey: '/library'),
    );
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService()..library.addAll(tracks),
      fileCacheGateway: _FakeFileCachePlatformGateway(
        coversByPath: <String, String>{
          for (final track in tracks) track.path: '/cache/${track.path}.image',
        },
      ),
      isActiveCoverKey: (key) =>
          key == PathMatcher.normalize(tracks.first.path),
    );

    for (final track in tracks) {
      await cache.futureForTrack(track);
    }

    expect(cache.resolvedForTrack(tracks.first), isNotNull);
    expect(cache.resolvedForTrack(tracks[1]), isNull);
    expect(cache.resolvedForTrack(tracks.last), isNotNull);
  });

  test('resolved folder cover cache trims old non-active entries', () async {
    final root = await Directory.systemTemp.createTemp(
      'cover_cache_folder_trim_',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final folders = <Directory>[];
    for (var index = 0; index < 301; index++) {
      final folder = Directory(
        '${root.path}${Platform.pathSeparator}folder_$index',
      );
      await folder.create();
      await File(
        '${folder.path}${Platform.pathSeparator}cover.jpg',
      ).writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
      folders.add(folder);
    }
    final activeFolderKey = PathMatcher.normalize(folders.first.path);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      isActiveCoverKey: (key) => key == activeFolderKey,
    );

    for (final folder in folders) {
      await cache.futureForFolder(folder.path);
    }

    expect(cache.resolvedForFolder(folders.first.path), isNotNull);
    expect(cache.resolvedForFolder(folders[1].path), isNull);
    expect(cache.resolvedForFolder(folders.last.path), isNotNull);
  });

  test('resolved remote cover cache trims old non-active entries', () async {
    final cover = await _temporaryCoverFile('remote_trim');
    final urls = List<String>.generate(
      301,
      (index) => 'https://example.com/cover_$index.jpg',
    );
    final activeRemoteKey = remoteCoverSearchKey(urls.first);
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService(),
      remoteCoverDownloader: (_) async => cover.path,
      isActiveCoverKey: (key) => key == activeRemoteKey,
    );

    for (final url in urls) {
      await cache.futureForRemoteCover(url);
    }

    expect(cache.resolvedForRemoteCover(urls.first), isNotNull);
    expect(cache.resolvedForRemoteCover(urls[1]), isNull);
    expect(cache.resolvedForRemoteCover(urls.last), isNotNull);
  });

  test('manual cover validity cache trims old non-active entries', () async {
    final tracks = List<MusicTrack>.generate(
      1201,
      (index) => _track(
        path: '/library/manual_$index.flac',
        groupKey: '/library',
        manualCoverPath: 'content://manual/$index',
        isSingle: true,
      ),
    );
    final activeTrackKey = PathMatcher.normalize(tracks.first.path);
    final activeManualKey = tracks.first.manualCoverPath;
    final cache = CoverArtworkCacheService(
      libraryService: LibraryService()..library.addAll(tracks),
      isActiveCoverKey: (key) =>
          key == activeTrackKey || key == activeManualKey,
    );

    for (final track in tracks) {
      await Future<void>.delayed(Duration.zero);
      await cache.futureForTrack(track);
    }

    expect(cache.manualCoverPathValidityCacheSize, lessThanOrEqualTo(1200));
    expect(cache.resolvedForTrack(tracks.first), tracks.first.manualCoverPath);
    expect(cache.resolvedForTrack(tracks.last), tracks.last.manualCoverPath);
  });

  test('scope invalidation only bumps generation for affected cache keys', () {
    final cache = CoverArtworkCacheService(libraryService: LibraryService());

    expect(cache.generation, 0);
    cache.invalidateFolder('/library/work');
    expect(cache.generation, 1);
    cache.invalidateFolders(['/library/work', '/library/other']);
    expect(cache.generation, 2);
    cache.invalidateAll();
    expect(cache.generation, 3);
  });

  test(
    'manual folder cover is not overwritten by an older automatic lookup',
    () async {
      const folder = 'content://library/work';
      const automaticCover = 'content://covers/automatic.jpg';
      const manualCover = 'content://covers/manual.jpg';
      final discovery = Completer<List<CoverImageReference>>();
      final gateway = _FakeFileCachePlatformGateway(
        coversByPath: const <String, String>{},
        discoveredImages: (_) => discovery.future,
      );
      final details = _MemoryAudioDetailCacheService();
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        fileCacheGateway: gateway,
        audioDetailCacheService: details,
      );

      final automaticLookup = cache.futureForFolder(folder);
      await Future<void>.delayed(Duration.zero);
      await cache.setFolderCoverSelection(
        folder,
        manualCover,
        newlySaved: true,
      );
      discovery.complete(const <CoverImageReference>[
        CoverImageReference(
          displayPath: automaticCover,
          sourcePath: automaticCover,
        ),
      ]);

      expect(await automaticLookup, manualCover);
      expect(cache.resolvedForFolder(folder), manualCover);
      expect(
        (await details.loadCardCoverSelection(
          AudioDetailTarget.libraryRootFolder(folder),
        )).path,
        manualCover,
      );
    },
  );

  test(
    'filesystem folder cover skips recursive index when a direct image exists',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'cover_direct_scan_root_',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final child = Directory('${root.path}${Platform.pathSeparator}child');
      await child.create();
      final directCover =
          '${child.path}${Platform.pathSeparator}direct-cover.jpg';
      final requests = <({String rootPath, bool recursive})>[];
      final library = LibraryService()..watchedLibraries.add(root.path);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        filesystemImageScanner: (rootPath, recursive) async {
          requests.add((rootPath: rootPath, recursive: recursive));
          return !recursive && rootPath == child.path
              ? <String>[directCover]
              : const <String>[];
        },
      );

      expect(await cache.futureForFolder(child.path), directCover);
      expect(requests, <({String rootPath, bool recursive})>[
        (rootPath: child.path, recursive: false),
      ]);
    },
  );

  test(
    'filesystem folder cover builds recursive root index after a direct miss',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'cover_recursive_scan_root_',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final child = Directory('${root.path}${Platform.pathSeparator}child');
      await child.create();
      final nestedCover =
          '${child.path}${Platform.pathSeparator}nested-cover.jpg';
      final requests = <({String rootPath, bool recursive})>[];
      final library = LibraryService()..watchedLibraries.add(root.path);
      final cache = CoverArtworkCacheService(
        libraryService: library,
        filesystemImageScanner: (rootPath, recursive) async {
          requests.add((rootPath: rootPath, recursive: recursive));
          return recursive && rootPath == root.path
              ? <String>[nestedCover]
              : const <String>[];
        },
      );

      expect(await cache.futureForFolder(child.path), nestedCover);
      expect(requests, <({String rootPath, bool recursive})>[
        (rootPath: child.path, recursive: false),
        (rootPath: root.path, recursive: true),
      ]);
    },
  );

  test(
    'filesystem image discovery reuses one index per library root',
    () async {
      final root = await Directory.systemTemp.createTemp('cover_root_index_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final child = Directory('${root.path}${Platform.pathSeparator}child');
      await child.create();
      final first = File('${child.path}${Platform.pathSeparator}first.jpg');
      await first.writeAsBytes(const <int>[1]);
      final sibling = Directory('${root.path}${Platform.pathSeparator}sibling');
      await sibling.create();
      await File(
        '${sibling.path}${Platform.pathSeparator}sibling.jpg',
      ).writeAsBytes(const <int>[3]);
      final library = LibraryService()..watchedLibraries.add(root.path);
      final cache = CoverArtworkCacheService(libraryService: library);

      expect(await cache.futureForFolder(root.path), first.path);
      expect(await cache.discoverCoverCandidatesInFolder(root.path), <String>[
        first.path,
        '${sibling.path}${Platform.pathSeparator}sibling.jpg',
      ]);
      expect(await cache.discoverCoverCandidatesInFolder(child.path), <String>[
        first.path,
      ]);
      final second = File('${child.path}${Platform.pathSeparator}second.png');
      await second.writeAsBytes(const <int>[2]);

      expect(await cache.discoverCoverCandidatesInFolder(child.path), <String>[
        first.path,
      ]);

      cache.invalidateFolder(child.path);
      expect(await cache.discoverCoverCandidatesInFolder(child.path), <String>[
        first.path,
        second.path,
      ]);
    },
  );

  test('trimMemory clears folder index and validity caches', () async {
    final root = await Directory.systemTemp.createTemp('cover_trim_memory_');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final child = Directory('${root.path}${Platform.pathSeparator}child');
    await child.create();
    final first = File('${child.path}${Platform.pathSeparator}first.jpg');
    await first.writeAsBytes(const <int>[1]);
    final library = LibraryService()..watchedLibraries.add(root.path);
    final cache = CoverArtworkCacheService(libraryService: library);

    expect(await cache.futureForFolder(root.path), first.path);
    cache.trimMemory();
    expect(cache.manualCoverPathValidityCacheSize, 0);
  });

  test(
    'scopeNotifier tolerates removeListener after dispose and invalidateAll clears cache before notifying',
    () async {
      final root = await Directory.systemTemp.createTemp('cover_scope_rev_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final cover = File('${root.path}${Platform.pathSeparator}cover.jpg');
      await cover.writeAsBytes(const <int>[0xff, 0xd8, 0xff, 0xd9]);
      final library = LibraryService()..addWatchedFolder(root.path);
      addTearDown(library.dispose);
      final cache = CoverArtworkCacheService(libraryService: library);

      expect(await cache.futureForFolder(root.path), cover.path);
      expect(cache.resolvedForFolder(root.path), cover.path);

      // Obtaining a notifier without listening must not retain/leak anything.
      final unused = cache.scopeNotifier('/unused/scope');
      expect(unused.value, 0);

      final listenable = cache.scopeNotifier(root.path);
      String? resolvedDuringNotify;
      var notifyCount = 0;
      void listener() {
        notifyCount++;
        resolvedDuringNotify = cache.resolvedForFolder(root.path);
      }

      listenable.addListener(listener);
      cache.invalidateAll();
      expect(notifyCount, 1);
      expect(resolvedDuringNotify, isNull);

      await cache.dispose();
      expect(() => listenable.removeListener(listener), returnsNormally);
      expect(() => listenable.addListener(listener), returnsNormally);
    },
  );
}

Future<void> _waitForCoverRepair(bool Function() repaired) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!repaired()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Cover repair did not complete.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<File> _temporaryCoverFile(String prefix) async {
  final directory = await Directory.systemTemp.createTemp('${prefix}_');
  addTearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  final file = File('${directory.path}${Platform.pathSeparator}cover.image');
  await file.writeAsBytes(<int>[0xff, 0xd8, 0xff, 0xd9]);
  return file;
}

class _FakeFileCachePlatformGateway extends FileCachePlatformGateway {
  _FakeFileCachePlatformGateway({
    required this.coversByPath,
    this.videoFramesByPath = const <String, String>{},
    this.discoveredImages,
    this.resolveTrackCoverHandler,
    this.resolveVideoFrameHandler,
  });

  final Map<String, String> coversByPath;
  final Map<String, String> videoFramesByPath;
  final Future<List<CoverImageReference>> Function(String path)?
  discoveredImages;
  final Future<String?> Function(String path, String? groupKey)?
  resolveTrackCoverHandler;
  final Future<String?> Function(String path)? resolveVideoFrameHandler;
  final List<String> resolveTrackCoverPaths = <String>[];
  final List<String?> resolveTrackCoverGroupKeys = <String?>[];

  @override
  Future<String?> resolveTrackCover({
    required String path,
    String? groupKey,
    String? rootFolder,
    bool propagateFailure = false,
  }) async {
    resolveTrackCoverPaths.add(path);
    resolveTrackCoverGroupKeys.add(groupKey);
    final handler = resolveTrackCoverHandler;
    if (handler != null) return handler(path, groupKey);
    return coversByPath[path];
  }

  @override
  Future<String?> cacheWorkImage(String folder, String source) async {
    final images =
        await discoveredImages?.call(folder) ?? const <CoverImageReference>[];
    return images
        .where((image) => image.sourcePath == source)
        .firstOrNull
        ?.displayPath;
  }

  @override
  Future<List<CoverImageReference>> discoverRootImages({
    required String path,
    String? groupKey,
    String? rootFolder,
    bool recursive = true,
    bool preferredOnly = false,
  }) async {
    final images =
        await discoveredImages?.call(path) ?? const <CoverImageReference>[];
    return preferredOnly ? images.take(1).toList() : images;
  }

  @override
  Future<String?> resolveVideoFrame({required String path, int? modifiedAtMs}) {
    return resolveVideoFrameHandler?.call(path) ??
        Future<String?>.value(videoFramesByPath[path]);
  }
}

class _MemoryTestPersistenceRepository extends TestPersistenceRepository {
  final Map<String, String> _settings = <String, String>{};

  @override
  Future<String?> loadAppSetting(String key) async => _settings[key];

  @override
  Future<void> saveAppSetting(String key, String? value) async {
    if (value == null) {
      _settings.remove(key);
    } else {
      _settings[key] = value;
    }
  }
}

class _MemoryAudioDetailCacheService extends AudioDetailCacheService {
  _MemoryAudioDetailCacheService({this.persistedPathOverride})
    : super(
        repository: AudioDetailRepository(
          databaseRepository: _MemoryTestPersistenceRepository(),
        ),
      );

  final String? persistedPathOverride;

  final Map<String, String?> _cardCoverPaths = <String, String?>{};
  final Map<String, bool> _cardCoverSelections = <String, bool>{};
  final List<AudioDetailTarget> loadedTargets = <AudioDetailTarget>[];
  final List<AudioDetailTarget> savedTargets = <AudioDetailTarget>[];

  String _key(AudioDetailTarget target) =>
      '${target.targetType.dbValue}|${PathMatcher.normalize(target.targetPath)}';

  void seedCardCover(
    AudioDetailTarget target,
    String path, {
    required bool selected,
  }) {
    final key = _key(target);
    _cardCoverPaths[key] = path;
    _cardCoverSelections[key] = selected;
  }

  @override
  Future<List<AudioDetailLoadResult>> loadMany(
    Iterable<AudioDetailTarget> targets, {
    bool Function()? isActive,
  }) async {
    return [
      for (final target in targets)
        () {
          loadedTargets.add(target);
          final key = _key(target);
          return AudioDetailLoadResult(
            detail: AudioDetail.empty(target).copyWith(
              cardCoverPath: _cardCoverPaths[key],
              cardCoverSelected: _cardCoverSelections[key] ?? false,
            ),
          );
        }(),
    ];
  }

  @override
  Future<({String? path, bool selected})> loadCardCoverSelection(
    AudioDetailTarget target,
  ) async {
    loadedTargets.add(target);
    final key = _key(target);
    return (
      path: _cardCoverPaths[key],
      selected: _cardCoverSelections[key] ?? false,
    );
  }

  @override
  Future<String?> saveCardCoverPath(
    AudioDetailTarget target,
    String? coverPath, {
    bool? selected,
    bool writeDocument = false,
  }) async {
    savedTargets.add(target);
    final key = _key(target);
    final previousPath = _cardCoverPaths[key];
    final previousSelected = _cardCoverSelections[key] ?? false;
    final persistedPath = coverPath == null
        ? null
        : persistedPathOverride ?? coverPath;
    _cardCoverPaths[key] = persistedPath;
    _cardCoverSelections[key] =
        persistedPath != null &&
        (selected ?? (previousPath == coverPath && previousSelected));
    return persistedPath;
  }
}

MusicTrack _track({
  required String path,
  required String groupKey,
  String? manualCoverPath,
  String? coverCachePath,
  bool isSingle = false,
  bool isVideo = false,
}) {
  return MusicTrack(
    path: path,
    displayName: 'Track',
    groupKey: groupKey,
    groupTitle: 'Work',
    groupSubtitle: groupKey,
    isSingle: isSingle,
    isVideo: isVideo,
    coverCachePath: coverCachePath,
    manualCoverPath: manualCoverPath,
  );
}

class _DelayedManualStatFile implements File {
  _DelayedManualStatFile(this.path, this._stat);

  @override
  final String path;
  final Future<FileStat> _stat;

  @override
  Future<FileStat> stat() => _stat;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ContentReadFile implements File {
  _ContentReadFile(this.file, this.reads);
  final File file;
  final Map<String, int> reads;
  @override
  String get path => file.path;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<int> length() => file.length();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);
  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    reads.update(path, (count) => count + 1, ifAbsent: () => 1);
    return file.openRead(start, end);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CountingTrackList extends ListBase<MusicTrack> {
  _CountingTrackList(this.values);
  final List<MusicTrack> values;
  int reads = 0;
  @override
  int get length => values.length;
  @override
  set length(int value) => values.length = value;
  @override
  MusicTrack operator [](int index) {
    reads++;
    return values[index];
  }

  @override
  void operator []=(int index, MusicTrack value) => values[index] = value;
}
