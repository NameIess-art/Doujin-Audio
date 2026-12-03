import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'support/runtime_test_models.dart';
import 'package:doujin_audio/app/application/audio_path_coordinator.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'support/test_persistence_repository.dart';
import 'package:doujin_audio/features/library/application/audio_detail_document_repository.dart';
import 'package:doujin_audio/features/library/data/audio_detail_json_codec.dart';
import 'package:doujin_audio/features/library/domain/audio_detail_store.dart';
import 'package:doujin_audio/features/library/domain/library_persistence_repository.dart';
import 'package:doujin_audio/features/library/application/library_scan_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_scan_data_source.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/library_metadata_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_organizer.dart';
import 'package:doujin_audio/features/library/application/library_snapshot_cache_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_cache_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/library_scanner_service.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/library_entry_editor_service.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize();

  final backgroundProbeConcurrency = Platform.isWindows ? 4 : 1;

  late AppRuntimeTestFixture fixture;
  late AppRuntimeGraph runtimeGraph;
  late PlaybackNotificationService notificationService;
  late Database db;

  setUp(() async {
    fixture = await AppRuntimeTestFixture.create();
    runtimeGraph = fixture.runtimeGraph;
    notificationService = fixture.notificationService;
    db = fixture.database;
  });

  tearDown(() async {
    await fixture.dispose(currentGraph: runtimeGraph);
  });

  for (final root in [
    '/library',
    'C:/library',
    'content://provider/tree/primary%3ALibrary',
  ]) {
    test(
      'empty work reconciliation persists without losing exclusions ($root)',
      () async {
        final library = runtimeGraph.library;
        library.configurePersistence(enabled: true);
        final prefix = root.startsWith('content://') ? '$root::' : '$root/';
        final deleted = '${prefix}Deleted';
        final kept = '${prefix}Kept';
        final excluded = '${prefix}Excluded';
        final media = root.startsWith('content://')
            ? '$root/document/opaque-id'
            : '$kept/01.mp3';
        final track = MusicTrack(
          path: media,
          displayName: '01',
          groupKey: kept,
          groupTitle: 'Kept',
          groupSubtitle: kept,
          isSingle: false,
        );
        library.addWatchedLibrary(root, notify: false);
        for (final folder in [deleted, kept, excluded]) {
          library.addWatchedFolder(folder, notify: false);
        }
        library.addTracks([track]);
        library.recordLibraryEntriesForTracks(
          root,
          [track],
          folderPaths: [deleted, kept, excluded],
        );
        library.setLibraryFolderExcluded(root, excluded, true);
        await library.flushPendingPersistence();
        library.reconcileLibraryDiskSnapshot(
          root,
          LibraryEntryDiskSnapshot(
            audioFilePaths: [],
            scannedFolderPaths: {},
            authoritative: false,
          ),
        );
        expect(library.childFoldersForLibrary(root), contains(deleted));
        final snapshot = LibraryEntryDiskSnapshot(
          audioFilePaths: [media],
          scannedFolderPaths: {deleted, kept, excluded},
          trackParentPaths: {PathMatcher.normalize(media): kept},
          authoritative: true,
        );
        final generation = library.tryBeginScan(source: root);
        library.reconcileLibraryDiskSnapshot(root, snapshot);
        expect(library.childFoldersForLibrary(root), contains(deleted));
        library.finishScan(generation);
        final retained = library.reconcileLibraryDiskSnapshot(root, snapshot);
        expect(retained, isNot(contains(deleted)));
        expect(
          retained,
          containsAll([kept, excluded].map(PathMatcher.normalize)),
        );
        await library.flushPendingPersistence();
        await library.loadPersistedState();
        expect(library.childFoldersForLibrary(root), isNot(contains(deleted)));
        expect(library.trackByPath(media), isNotNull);
        expect(
          library.isLibraryFolderExplicitlyExcluded(root, excluded),
          isTrue,
        );
        expect(
          library
              .libraryEntriesForLibrary(root)
              .any(
                (entry) => PathMatcher.equalsNormalized(entry.path, deleted),
              ),
          isFalse,
        );
      },
    );
  }

  for (final restore in ['track', 'folder', 'all']) {
    test(
      'recoverable exclusion retains user state with $restore restore',
      () async {
        final library = runtimeGraph.library;
        final repository = library.databaseRepository;
        const root = '/retained-library';
        const folder = '$root/work';
        final original = MusicTrack(
          path: path.normalize('$folder/01.mp3'),
          displayName: '01',
          groupKey: path.normalize(folder),
          groupTitle: 'work',
          groupSubtitle: folder,
          isSingle: false,
          isFavorite: true,
          tags: const ['user-tag'],
          duration: const Duration(minutes: 5),
          lastPlayedPosition: const Duration(seconds: 42),
          lastPlayedAt: DateTime(2026, 10, 25),
          manualCoverPath: '$folder/manual.jpg',
          lyricsPath: '$folder/01.lrc',
        );
        library.configurePersistence(enabled: true);
        library.addWatchedLibrary(root);
        library.addTracks([original]);
        await library.flushPendingPersistence();
        await repository.insertTracks([original]);

        if (restore == 'track') {
          library.setLibraryTrackExcluded(root, original.path, true);
        } else {
          library.setLibraryFolderExcluded(root, folder, true);
        }
        await pumpEventQueue();
        await library.flushPendingPersistence();
        expect(library.trackByPath(original.path), isNull);
        expect(
          (await repository.loadTrackDetail(original.path))?.isFavorite,
          true,
        );

        await library.resetPersistedState();
        await library.loadPersistedState();
        expect(library.trackByPath(original.path), isNull);
        if (restore == 'track') {
          library.setLibraryTrackExcluded(root, original.path, false);
        } else if (restore == 'folder') {
          library.setLibraryFolderExcluded(root, folder, false);
        } else {
          await library.clearLibraryExclusions(root);
        }
        for (
          var i = 0;
          i < 100 && library.trackByPath(original.path) == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await library.flushPendingPersistence();
        final restored = library.trackByPath(original.path)!;
        expect(restored.isFavorite, true);
        expect(restored.tags, original.tags);
        expect(restored.lastPlayedPosition, original.lastPlayedPosition);
        expect(restored.lastPlayedAt, original.lastPlayedAt);
        expect(restored.duration, original.duration);
        expect(restored.manualCoverPath, original.manualCoverPath);
        expect(restored.lyricsPath, original.lyricsPath);
        expect(
          (await repository.loadTrackDetail(original.path))?.tags,
          original.tags,
        );
      },
    );
  }

  test(
    'stale destination index rejects a rename before moving the file',
    () async {
      final root = await Directory.systemTemp.createTemp('stale_rename_');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(
        path.join(root.path, 'A.mp3'),
      ).writeAsString('audio');
      final destination = path.join(root.path, 'B.mp3');
      final library = runtimeGraph.library;
      final repository = library.databaseRepository;
      library.configurePersistence(enabled: true);
      await repository.insertTracks([
        for (final file in [source.path, destination])
          MusicTrack(
            path: file,
            displayName: path.basename(file),
            groupKey: root.path,
            groupTitle: 'Work',
            groupSubtitle: root.path,
            isSingle: false,
          ),
      ]);

      await expectLater(
        library.renameWorkEntryToName(
          libraryRootPath: root.path,
          entryPath: source.path,
          targetName: 'B',
          isMedia: true,
          isDirectory: false,
        ),
        throwsA(isA<AudioDetailRenameException>()),
      );
      expect(await source.readAsString(), 'audio');
      expect(await File(destination).exists(), isFalse);
      expect(await repository.loadTrackDetail(source.path), isNotNull);
      expect(await repository.loadTrackDetail(destination), isNotNull);
    },
  );

  test(
    'Windows case-only rename updates disk and the library index',
    () async {
      final root = await Directory.systemTemp.createTemp('case_rename_');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(path.join(root.path, 'Track.mp3')).create();
      final library = runtimeGraph.library;
      final repository = library.databaseRepository;
      final original = MusicTrack(
        path: source.path,
        displayName: 'Track',
        groupKey: root.path,
        groupTitle: 'Work',
        groupSubtitle: root.path,
        isSingle: false,
        isFavorite: true,
      );
      library.configurePersistence(enabled: true);
      library.addTracks([original], persist: false);
      await repository.insertTracks([original]);

      final renamed = await library.renameWorkEntryToName(
        libraryRootPath: root.path,
        entryPath: source.path,
        targetName: 'TRACK',
        isMedia: true,
        isDirectory: false,
      );
      expect(
        await root.list().map((file) => path.basename(file.path)).single,
        'TRACK.mp3',
      );
      expect(library.trackByPath(renamed)?.path, renamed);
      expect((await repository.loadTrackDetail(renamed))?.isFavorite, isTrue);
      expect(await repository.loadTrackDetail(source.path), isNull);
    },
    skip: !Platform.isWindows,
  );

  for (final renameFolder in [false, true]) {
    test(
      'renaming an excluded ${renameFolder ? 'folder' : 'track'} retains user state',
      () async {
        final root = await Directory.systemTemp.createTemp('excluded_rename_');
        addTearDown(() => root.delete(recursive: true));
        final folder = await Directory(path.join(root.path, 'work')).create();
        final file = await File(
          path.join(folder.path, '01.mp3'),
        ).writeAsString('audio');
        final library = runtimeGraph.library;
        final repository = library.databaseRepository;
        final original = MusicTrack(
          path: file.path,
          displayName: '01',
          groupKey: folder.path,
          groupTitle: 'work',
          groupSubtitle: folder.path,
          isSingle: false,
          isFavorite: true,
          tags: const ['user-tag'],
          lastPlayedPosition: const Duration(seconds: 42),
        );
        library.configurePersistence(enabled: true);
        library.addWatchedLibrary(root.path);
        library.addTracks([original]);
        await library.flushPendingPersistence();
        await repository.insertTracks([original]);
        library.setLibraryTrackExcluded(root.path, file.path, true);
        await pumpEventQueue();
        await library.flushPendingPersistence();
        final renamed = await runtimeGraph.audioPaths.renameWorkEntryToName(
          libraryRootPath: root.path,
          entryPath: renameFolder ? folder.path : file.path,
          targetName: 'renamed',
          isMedia: !renameFolder,
          isDirectory: renameFolder,
        );
        final nextPath = renameFolder ? path.join(renamed, '01.mp3') : renamed;
        expect(library.trackByPath(nextPath), isNull);
        expect(await repository.loadTrackDetail(file.path), isNull);
        library.setLibraryTrackExcluded(root.path, nextPath, false);
        for (var i = 0; i < 100 && library.trackByPath(nextPath) == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final restored = library.trackByPath(nextPath)!;
        expect(restored.isFavorite, true);
        expect(restored.tags, original.tags);
        expect(restored.lastPlayedPosition, original.lastPlayedPosition);
      },
    );
  }

  for (final cleanup in ['root', 'missing entry', 'missing entry batch']) {
    test(
      'permanent $cleanup cleanup deletes retained excluded records',
      () async {
        final library = runtimeGraph.library;
        final repository = library.databaseRepository;
        const root = '/excluded-cleanup';
        final audio = MusicTrack(
          path: path.normalize('$root/work/01.mp3'),
          displayName: '01',
          groupKey: path.normalize('$root/work'),
          groupTitle: 'work',
          groupSubtitle: root,
          isSingle: false,
          isFavorite: true,
        );
        library.configurePersistence(enabled: true);
        library.addWatchedLibrary(root);
        library.addTracks([audio]);
        await library.flushPendingPersistence();
        library.setLibraryTrackExcluded(root, audio.path, true);
        await pumpEventQueue();
        await library.flushPendingPersistence();
        expect(await repository.loadTrackDetail(audio.path), isNotNull);
        if (cleanup == 'root') {
          await library.removeFolder(root);
        } else {
          if (cleanup.endsWith('batch')) await library.beginLibraryBatch();
          library.removeLibraryEntriesByPaths(root, [audio.path]);
          if (cleanup.endsWith('batch')) await library.endLibraryBatch();
        }
        await pumpEventQueue();
        await library.flushPendingPersistence();
        expect(await repository.loadTrackDetail(audio.path), isNull);
        await library.resetPersistedState();
        await library.loadPersistedState();
        expect(library.trackByPath(audio.path), isNull);
      },
    );
  }

  for (final action in [
    'new exclusions',
    'root removal',
    'entry removal',
    'clear entry removal',
  ]) {
    test(
      'pending folder restore respects $action',
      () async {
        final repository = _BlockingRestoreRepository(AppDatabase.test(db));
        final library = LibraryFacade.create(
          databaseRepository: repository,
          jsonDocumentStore: TestJsonDocumentStore(),
        );
        addTearDown(library.dispose);
        addTearDown(() {
          if (!repository.release.isCompleted) repository.release.complete();
        });
        const root = '/pending-restore';
        const folder = '$root/work';
        final tracks = [
          for (final name in ['a', 'b'])
            MusicTrack(
              path: path.normalize('$folder/$name.mp3'),
              displayName: name,
              groupKey: path.normalize(folder),
              groupTitle: 'work',
              groupSubtitle: folder,
              isSingle: false,
              isFavorite: true,
            ),
        ];
        library.addWatchedLibrary(root);
        library.addTracks(tracks);
        await library.flushPendingPersistence();
        library.setLibraryFolderExcluded(root, folder, true);
        await pumpEventQueue();
        await library.flushPendingPersistence();
        repository.blockedPath = tracks.last.path;
        final restoration = action.startsWith('clear')
            ? library.clearLibraryExclusions(root)
            : null;
        if (restoration == null) {
          library.setLibraryFolderExcluded(root, folder, false);
        }
        await repository.started.future;
        if (action == 'root removal') {
          await library.removeFolder(root);
        } else if (action.endsWith('entry removal')) {
          library.removeLibraryEntriesByPaths(root, [tracks.first.path]);
          await pumpEventQueue();
        } else {
          library.setLibraryTrackExcluded(root, tracks.first.path, true);
          await pumpEventQueue();
        }
        repository.release.complete();
        await restoration;
        await pumpEventQueue(times: 100);
        await library.flushPendingPersistence();
        expect(library.trackByPath(tracks.first.path), isNull);
        if (action == 'root removal') expect(library.library, isEmpty);
      },
    );
  }

  test('opaque SAF rescan prunes only tracks from the confirmed root', () {
    const root = 'content://provider/tree/root';
    const other = 'content://provider/tree/other';
    MusicTrack track(String grant, String id) => MusicTrack(
      path: '$grant/document/$id',
      displayName: id,
      groupKey: '$grant::Work',
      groupTitle: 'Work',
      groupSubtitle: 'Work',
      isSingle: false,
    );
    runtimeGraph.library.addTracks([
      track(root, 'kept'),
      track(root, 'deleted'),
      track(other, 'outside'),
    ], persist: false);
    runtimeGraph.library.removeTracksDeletedFromFolder(root, {
      '$root/document/kept',
    });
    expect(runtimeGraph.library.library.map((track) => track.path), [
      '$root/document/kept',
      '$other/document/outside',
    ]);
  });

  test(
    'startup maintenance waits for foreground and interaction idle',
    () async {
      final library = runtimeGraph.library;
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      const migration = 'audio_detail_document_read_only_import_v3';
      // Keep this lifecycle test away from the host's legacy artwork caches.
      await repository.saveAppSetting('cover_artwork_cache_migration_v1', '1');
      library.setBackgroundMode(true);
      library.schedulePostStartupMaintenance();
      await Future<void>.delayed(const Duration(milliseconds: 3300));
      expect(await repository.loadAppSetting(migration), isNull);

      library.setInteractionPaused(true);
      library.setBackgroundMode(false);
      await Future<void>.delayed(const Duration(milliseconds: 3300));
      expect(await repository.loadAppSetting(migration), isNull);

      library.setInteractionPaused(false);
      await _waitForLibrarySetting(repository, migration, '1');
    },
  );

  test('persistence reset cancels maintenance waiting in background', () async {
    final library = runtimeGraph.library;
    library.setBackgroundMode(true);
    library.schedulePostStartupMaintenance();
    await library.prepareForPersistedStateReset().timeout(
      const Duration(seconds: 1),
    );
  });

  test(
    'duration backfill waits for foreground and pauses between batches',
    () async {
      final root = await Directory.systemTemp.createTemp('duration_idle_');
      addTearDown(() => root.delete(recursive: true));
      final library = runtimeGraph.library;
      library.addWatchedFolder(root.path, notify: false);
      final tracks = List.generate(
        backgroundProbeConcurrency + 1,
        (index) => _localDurationTrack(root.path, filename: '$index.mp3'),
      );
      library.addTracks(tracks, persist: false);
      library.setBackgroundMode(true);
      final firstBatch = Completer<void>();
      final requestedPaths = <String>[];
      final backfill = library.backfillMissingLibraryDurations(
        durationReader: (trackPath) async {
          requestedPaths.add(trackPath);
          if (requestedPaths.length == backgroundProbeConcurrency) {
            library.setInteractionPaused(true);
            firstBatch.complete();
          }
          return const Duration(seconds: 25);
        },
      );
      await pumpEventQueue();
      expect(requestedPaths, isEmpty);

      library.setBackgroundMode(false);
      await firstBatch.future;
      await pumpEventQueue();
      expect(requestedPaths, hasLength(backgroundProbeConcurrency));

      library.setInteractionPaused(false);
      await backfill;
      expect(requestedPaths, tracks.map((track) => track.path));
      expect(
        library.library.map((track) => track.duration),
        everyElement(const Duration(seconds: 25)),
      );
    },
  );

  for (final chunkApplied in [false, true]) {
    test(
      'folder removal waits for refresh rollback (chunkApplied=$chunkApplied)',
      () async {
        final root = await Directory.systemTemp.createTemp('scan_remove_');
        addTearDown(() => root.delete(recursive: true));
        final library = runtimeGraph.library;
        library.configurePersistence(enabled: true);
        final original = _localDurationTrack(root.path, filename: 'old.mp3');
        final discoveredPath = path.join(root.path, 'new.mp3');
        library.addWatchedFolder(root.path);
        library.addTracks([original]);
        await library.flushPendingPersistence();
        final started = Completer<void>();
        final release = Completer<void>();
        Future<void> blockScan() async {
          started.complete();
          await release.future;
        }

        final source = _JsonPreservationScanDataSource()
          ..configure(
            selectedPath: root.path,
            tracks: [_scannedTrackForPath(discoveredPath)],
            beforeChunk: chunkApplied ? null : blockScan,
            afterChunk: chunkApplied ? blockScan : null,
          );
        final scan = LibraryScannerService(dataSource: source)
            .refreshWatchedFolders(
              provider: library,
              labels: const LibraryScanLabels(
                chooseMusicFolder: '',
                chooseLibraryFolder: '',
                chooseAudioFiles: '',
                importedFiles: '',
                manuallySelectedFiles: '',
              ),
            );
        await started.future;
        expect(
          library.trackByPath(discoveredPath),
          chunkApplied ? isNotNull : isNull,
        );
        final removal = library.removeFolder(root.path);
        var removed = false;
        unawaited(removal.then((_) => removed = true));
        await Future<void>.delayed(Duration.zero);
        expect(library.isScanning, isFalse);
        expect(removed, isFalse);
        expect(library.tryBeginScan(source: root.path), 0);

        release.complete();
        expect((await scan).code, LibraryScanOutcomeCode.cancelled);
        expect(await removal, LibraryRemovalKind.standaloneFolderPermanent);
        await library.flushPendingPersistence();
        expect(library.library, isEmpty);
        expect(library.watchedFolders, isEmpty);
        expect(library.libraryEntriesForLibrary(root.path), isEmpty);
        expect(await library.databaseRepository.loadAllTracks(), isEmpty);
        await library.loadPersistedState();
        expect(library.library, isEmpty);
        expect(library.watchedFolders, isEmpty);
        expect(library.libraryEntriesForLibrary(root.path), isEmpty);
        final nextGeneration = library.tryBeginScan(source: root.path);
        expect(nextGeneration, greaterThan(0));
        library.finishScan(nextGeneration);
      },
    );
  }

  for (final kind in ['media', 'folder', 'detail']) {
    test('rename $kind waits for a captured scan to retire', () async {
      final root = await Directory.systemTemp.createTemp('scan_rename_');
      addTearDown(() => root.delete(recursive: true));
      final folder = await Directory(path.join(root.path, 'old')).create();
      final file = await File(
        path.join(folder.path, 'old.mp3'),
      ).writeAsString('audio');
      final library = runtimeGraph.library;
      library.addWatchedLibrary(root.path);
      library.addTracks([
        _localDurationTrack(folder.path, filename: 'old.mp3'),
      ]);
      final started = Completer<void>();
      final release = Completer<void>();
      final source = _JsonPreservationScanDataSource()
        ..configure(
          selectedPath: root.path,
          tracks: [_scannedTrackForPath(file.path)],
          beforeChunk: () async {
            started.complete();
            await release.future;
          },
        );
      final scan = LibraryScannerService(dataSource: source)
          .refreshWatchedFolders(
            provider: library,
            labels: const LibraryScanLabels(
              chooseMusicFolder: '',
              chooseLibraryFolder: '',
              chooseAudioFiles: '',
              importedFiles: '',
              manuallySelectedFiles: '',
            ),
          );
      await started.future;
      final rename = kind == 'detail'
          ? library
                .renameAudioDetailTargetToName(
                  AudioDetail.empty(
                    AudioDetailTarget.singleAudioFile(file.path),
                  ),
                  'new',
                )
                .then((result) => result.detail.target.targetPath)
          : library.renameWorkEntryToName(
              libraryRootPath: root.path,
              entryPath: kind == 'folder' ? folder.path : file.path,
              targetName: 'new',
              isMedia: kind == 'media',
              isDirectory: kind == 'folder',
            );
      var renamed = false;
      unawaited(rename.then((_) => renamed = true));
      await Future<void>.delayed(Duration.zero);
      expect(renamed, isFalse);
      expect(await file.exists(), isTrue);
      expect(library.tryBeginScan(source: root.path), 0);
      release.complete();
      expect((await scan).code, LibraryScanOutcomeCode.cancelled);
      final newPath = await rename;
      final newTrackPath = kind == 'folder'
          ? path.join(newPath, 'old.mp3')
          : newPath;
      expect(await File(newTrackPath).exists(), isTrue);
      expect(library.trackByPath(newTrackPath), isNotNull);
      expect(library.trackByPath(file.path), isNull);
      final nextGeneration = library.tryBeginScan(source: root.path);
      expect(nextGeneration, greaterThan(0));
      library.finishScan(nextGeneration);
    });
  }

  for (final folder in [false, true]) {
    for (final undo in [false, true]) {
      test(
        'refresh commits current ${folder ? 'folder' : 'track'} exclusion (undo=$undo)',
        () async {
          const root = 'C:/library';
          const child = '$root/work';
          final track = _localDurationTrack(child);
          final library = runtimeGraph.library;
          library.addWatchedLibrary(root);
          library.addTracks([track]);
          void setExcluded(bool excluded) => folder
              ? library.setLibraryFolderExcluded(root, child, excluded)
              : library.setLibraryTrackExcluded(root, track.path, excluded);
          if (undo) setExcluded(true);
          final source = _JsonPreservationScanDataSource()
            ..configure(
              selectedPath: root,
              childFolders: [child],
              tracks: [_scannedTrackForPath(track.path)],
              beforeChunk: () async {
                setExcluded(!undo);
                await Future<void>.delayed(Duration.zero);
              },
            );
          await LibraryScannerService(dataSource: source).refreshWatchedFolders(
            provider: library,
            labels: const LibraryScanLabels(
              chooseMusicFolder: '',
              chooseLibraryFolder: '',
              chooseAudioFiles: '',
              importedFiles: '',
              manuallySelectedFiles: '',
            ),
          );
          expect(library.isLibraryPathExcluded(root, track.path), !undo);
          expect(library.trackByPath(track.path), undo ? isNotNull : isNull);
          expect(
            library
                .libraryEntriesForLibrary(root)
                .singleWhere((entry) => entry.path == track.path)
                .isExcluded,
            !undo,
          );
          if (folder && !undo) {
            expect(library.watchedFolders, isNot(contains(child)));
          }
        },
      );
    }
  }

  for (final disposed in [false, true]) {
    test(
      'rename releases scan exclusion after failure (disposed=$disposed)',
      () async {
        final library = LibraryFacade.create(
          databaseRepository: TestPersistenceRepository(
            database: AppDatabase.test(db),
          ),
          jsonDocumentStore: TestJsonDocumentStore(),
        );
        if (!disposed) addTearDown(library.dispose);
        final generation = library.tryBeginScan(source: '/missing');
        final rename = library.renameWorkEntryToName(
          libraryRootPath: '/missing',
          entryPath: '/missing/file.mp3',
          targetName: 'new',
          isMedia: true,
          isDirectory: false,
        );
        final failure = expectLater(
          rename,
          disposed ? throwsStateError : throwsA(isA<FileSystemException>()),
        );
        if (disposed) await library.dispose();
        library.finishScan(generation);
        await failure;
        final nextGeneration = library.tryBeginScan(source: '/missing');
        expect(nextGeneration, disposed ? 0 : greaterThan(0));
        if (nextGeneration != 0) library.finishScan(nextGeneration);
      },
    );
  }

  for (final undo in [false, true]) {
    test(
      'cancelled refresh preserves current exclusion state (undo=$undo)',
      () async {
        const root = 'C:/library';
        final track = _localDurationTrack(root);
        final library = runtimeGraph.library;
        library.addWatchedLibrary(root);
        library.addTracks([track]);
        if (undo) library.setLibraryTrackExcluded(root, track.path, true);
        final exclusions = library.libraryExclusionMatcherForLibrary(root);
        final entries = library.libraryEntrySnapshotForLibrary(root);
        await library.beginStagedLibraryRefresh();
        library.setLibraryTrackExcluded(root, track.path, !undo);
        await Future<void>.delayed(Duration.zero);
        library.applyStagedLibraryRefreshChunk(
          sourceFolderPath: root,
          libraryRoot: root,
          tracks: undo ? const [] : [track],
          entryTracks: [track],
          exclusionMatcher: exclusions,
          entrySnapshot: entries,
        );
        await library.finishStagedLibraryRefresh(commit: false);
        expect(library.isLibraryPathExcluded(root, track.path), !undo);
        expect(library.trackByPath(track.path), undo ? isNotNull : isNull);
        expect(
          library
              .libraryEntriesForLibrary(root)
              .singleWhere((entry) => entry.path == track.path)
              .isExcluded,
          !undo,
        );
      },
    );
  }

  test(
    'reset rejects a pending restore without cancelling its replacement',
    () async {
      final repository = _BlockingStartupRepository(AppDatabase.test(db));
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      final oldTrack = _localDurationTrack('/library/old');
      final newTrack = _localDurationTrack('/library/new');
      final oldRestore = library.loadPersistedState();
      expect(repository.requests, hasLength(1));
      await library.resetPersistedState();
      final newRestore = library.loadPersistedState();
      expect(newRestore, isNot(same(oldRestore)));
      expect(repository.requests, hasLength(2));
      expect(library.loadPersistedState(), same(newRestore));

      repository.requests[0].complete([oldTrack]);
      await oldRestore;
      expect(library.library, isEmpty);
      expect(library.state.isInitialized, false);
      expect(library.loadPersistedState(), same(newRestore));
      expect(repository.requests, hasLength(2));
      repository.requests[1].complete([newTrack]);
      await newRestore;
      final revision = library.structureRevision;

      expect(library.state.isInitialized, true);
      expect(library.library.single.path, newTrack.path);
      expect(library.trackByPath(oldTrack.path), isNull);
      expect(library.structureRevision, revision);
      expect(library.snapshotCacheService.cardSnapshotRevision, revision);
    },
  );

  test(
    'reset skips a late catalog migration from the replaced persisted load',
    () async {
      final repository = _BlockingMigrationRepository(AppDatabase.test(db));
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      final oldRestore = library.loadPersistedState();
      expect(repository.oldCatalogReads, hasLength(3));
      await library.resetPersistedState();
      final newTrack = _localDurationTrack('/library/new');
      await repository.upsertTracks([newTrack]);
      await repository.saveAppSetting(
        'group_order_v1',
        jsonEncode([newTrack.groupKey]),
      );
      await repository.saveAppSetting('watched_folders_v1', '[]');
      final newLibraries = jsonEncode(['/library/new']);
      await repository.saveAppSetting('watched_libraries_v1', newLibraries);
      repository.blockOldRead = false;
      await library.loadPersistedState();

      for (final read in repository.oldCatalogReads.values) {
        read.complete(null);
      }
      repository.oldTracks.complete([_localDurationTrack('/library/old')]);
      await oldRestore;

      expect(repository.catalogCommitCount, 0);
      expect(
        await repository.loadAppSetting('watched_libraries_v1'),
        newLibraries,
      );
      expect(library.watchedLibraries, ['/library/new']);
      expect(library.library.single.path, newTrack.path);
    },
  );

  test(
    'disposed library never publishes a pending persisted restore',
    () async {
      final repository = _BlockingStartupRepository(AppDatabase.test(db));
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      final published = <bool>[];
      final subscription = library.states.listen(
        (state) => published.add(state.isInitialized),
      );
      addTearDown(subscription.cancel);
      final restore = library.loadPersistedState();
      await library.dispose();
      repository.requests.single.complete([
        _localDurationTrack('/library/old'),
      ]);
      await restore;

      expect(library.state.isInitialized, false);
      expect(library.library, isEmpty);
      expect(published, isNot(contains(true)));
    },
  );

  test('disposed library never commits a late catalog migration', () async {
    final repository = _BlockingMigrationRepository(AppDatabase.test(db));
    final library = LibraryFacade.create(
      databaseRepository: repository,
      jsonDocumentStore: TestJsonDocumentStore(),
    );
    final restore = library.loadPersistedState();
    await library.dispose();
    const currentLibraries = '["/library/current"]';
    await repository.saveAppSetting('watched_libraries_v1', currentLibraries);
    for (final read in repository.oldCatalogReads.values) {
      read.complete(null);
    }
    repository.oldTracks.complete([_localDurationTrack('/library/old')]);
    await restore;
    repository.blockOldRead = false;

    expect(repository.catalogCommitCount, 0);
    expect(
      await repository.loadAppSetting('watched_libraries_v1'),
      currentLibraries,
    );
    expect(library.library, isEmpty);
    expect(library.state.isInitialized, false);
  });

  test(
    'disposed library invalidates a pending card snapshot publication',
    () async {
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final track = _localDurationTrack('/library/old');
      final service = LibraryService()
        ..library.add(track)
        ..addWatchedFolder(track.groupKey);
      final details = AudioDetailCacheService(
        repository: AudioDetailRepository(databaseRepository: repository),
      );
      final result = Completer<LibraryTreeSnapshot>();
      final snapshots = LibrarySnapshotCacheService(
        libraryService: service,
        detailCacheService: details,
        cardSnapshotBuilder: (_) => result.future,
      );
      final library = LibraryFacade.create(
        databaseRepository: repository,
        service: service,
        detailCacheService: details,
        snapshotCacheService: snapshots,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      var commits = 0;
      final snapshot = snapshots.cardSnapshot(onCommitted: () => commits++);
      await library.dispose();
      result.complete(
        const LibraryOrganizer().buildCardTree(
          tracks: [track],
          watchedFolders: [track.groupKey],
        ),
      );
      await snapshot;

      expect(snapshots.cards, isEmpty);
      expect(snapshots.cardSnapshotRevision, -1);
      expect(commits, 0);
    },
  );

  test(
    'startup restores the catalog without writing directory settings',
    () async {
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final track = _localDurationTrack('/library/作品 A');
      await repository.upsertTracks([track]);
      await repository.commitLibraryBatch(
        tracks: const [],
        entries: [
          LibraryEntry.track(
            libraryPath: '/library',
            track: track,
            state: LibraryEntryState.active,
          ),
        ],
        catalogSettings: {
          'group_order_v1': jsonEncode([track.groupKey]),
          'watched_folders_v1': '[]',
          'watched_libraries_v1': jsonEncode(['/library']),
        },
      );
      repository.catalogCommitCount = 0;
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      final first = library.loadPersistedState();
      expect(identical(first, library.loadPersistedState()), true);
      await first;
      expect(library.state.isInitialized, true);
      expect(library.trackByPath(track.path), isNotNull);
      expect(library.libraryEntriesForLibrary('/library'), hasLength(1));
      expect(
        library.snapshotCacheService.cardSnapshotRevision,
        library.structureRevision,
      );
      expect(repository.catalogCommitCount, 0);
      await library.loadPersistedState();
      expect(library.library, hasLength(1));
      expect(repository.catalogCommitCount, 0);
    },
  );

  test(
    'startup exclusions filter memory without deleting persisted tracks',
    () async {
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final track = _localDurationTrack('/library/作品 A');
      await repository.upsertTracks([track]);
      await repository.commitLibraryBatch(
        tracks: const [],
        entries: [
          LibraryEntry.track(
            libraryPath: '/library',
            track: track,
            state: LibraryEntryState.excluded,
          ),
        ],
        catalogSettings: {
          'group_order_v1': '[]',
          'watched_folders_v1': '[]',
          'watched_libraries_v1': jsonEncode(['/library']),
        },
      );
      repository.catalogCommitCount = 0;
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      await library.loadPersistedState();
      expect(library.library, isEmpty);
      expect(
        library.isLibraryTrackExplicitlyExcluded('/library', track.path),
        true,
      );
      expect(await repository.loadTrackDetail(track.path), isNotNull);
      expect(repository.catalogCommitCount, 0);
    },
  );

  test('folder rename writes only the changed catalog lists once', () async {
    await runtimeGraph.runtime.dispose();
    final root = await Directory.systemTemp.createTemp('catalog_rename_');
    addTearDown(() => root.delete(recursive: true));
    final source = await Directory(path.join(root.path, 'Old')).create();
    final repository = _CountingTestPersistenceRepository(AppDatabase.test(db));
    await repository.commitLibraryBatch(
      tracks: const [],
      entries: const [],
      catalogSettings: {
        'group_order_v1': '[]',
        'watched_folders_v1': jsonEncode([source.path]),
        'watched_libraries_v1': jsonEncode([root.path]),
      },
    );
    runtimeGraph = createTestRuntimeGraph(
      notificationService: notificationService,
      persistenceRepository: repository,
      jsonDocumentStore: TestJsonDocumentStore(),
      skipPersistence: false,
    );
    final library = runtimeGraph.library;
    await library.loadPersistedState();
    repository.catalogCommitCount = 0;

    final renamed = await library.renameWorkEntryToName(
      libraryRootPath: root.path,
      entryPath: source.path,
      targetName: 'New',
      isMedia: false,
      isDirectory: true,
    );

    expect(repository.catalogCommitCount, 1);
    expect(repository.lastCatalogSettings, {
      'watched_folders_v1': jsonEncode([renamed]),
    });
    await library.resetPersistedState();
    await library.loadPersistedState();
    expect(library.watchedFolders, [renamed]);
    expect(library.watchedLibraries, [root.path]);
    expect(repository.catalogCommitCount, 1);
  });

  test(
    'cold startup duration writes preserve tags and raw remote JSON',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'startup_duration_write_',
      );
      addTearDown(() => root.delete(recursive: true));
      final database = AppDatabase.test(db);
      final repository = TestPersistenceRepository(database: database);
      final tracks =
          [
                _localDurationTrack(root.path, filename: 'backfill.mp3'),
                _localDurationTrack(root.path, filename: 'native.mp3'),
              ]
              .map(
                (track) => track.copyWith(
                  tags: ['ordered', 'tags'],
                  remoteMetadata: {'id': 7},
                  remoteMetadataKind: 'asmr.one',
                ),
              )
              .toList();
      await repository.upsertTracks(tracks);
      const rawJson = ' { "id" : 7 } ';
      await db.update('track_remote_metadata', {
        'remote_metadata_json': rawJson,
      });
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      await library.loadPersistedState();
      library.addWatchedFolder(root.path, notify: false);
      expect(
        library.library.every(
          (track) => track.tags.isEmpty && track.remoteMetadata == null,
        ),
        isTrue,
      );
      library.updateTrackDuration(
        tracks.last.path,
        const Duration(seconds: 15),
      );
      await library.backfillMissingLibraryDurations(
        durationReader: (_) async => const Duration(seconds: 25),
      );
      final complete = await repository.loadAllTracks();
      expect(complete.map((track) => track.duration), [
        const Duration(seconds: 25),
        const Duration(seconds: 15),
      ]);
      expect(
        complete.every((track) => track.tags.join(',') == 'ordered,tags'),
        isTrue,
      );
      expect(
        (await db.query(
          'track_remote_metadata',
        )).map((row) => row['remote_metadata_json']),
        [rawJson, rawJson],
      );
    },
  );

  test(
    'duration commit retains edits and deletions while persistence is pending',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'duration_commit_race_',
      );
      addTearDown(() => root.delete(recursive: true));
      final repository = _BlockingDurationRepository(AppDatabase.test(db));
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      addTearDown(() {
        if (!repository.release.isCompleted) repository.release.complete();
      });
      final tracks = [
        _localDurationTrack(root.path, filename: 'edited.mp3'),
        _localDurationTrack(root.path, filename: 'deleted.mp3'),
      ];
      await repository.upsertTracks(tracks);
      library.addWatchedFolder(root.path, notify: false);
      library.addTracks(tracks, persist: false);
      final backfill = library.backfillMissingLibraryDurations(
        durationReader: (_) async => const Duration(seconds: 25),
      );
      await repository.started.future;
      library.addOrReplaceTracks(
        [
          tracks.first.copyWith(
            isFavorite: true,
            tags: ['new edit'],
            manualCoverPath: '/covers/new.jpg',
          ),
        ],
        persist: false,
        mergeExistingState: false,
      );
      await library.removeTrack(tracks.last.path);
      repository.release.complete();
      await backfill;
      final edited = library.trackByPath(tracks.first.path)!;
      expect(edited.duration, const Duration(seconds: 25));
      expect(edited.isFavorite, isTrue);
      expect(edited.tags, ['new edit']);
      expect(edited.manualCoverPath, '/covers/new.jpg');
      expect(library.trackByPath(tracks.last.path), isNull);
      expect(await repository.loadTrackDetail(tracks.last.path), isNull);
    },
  );

  test('native duration snapshot keeps cold startup deferred data', () async {
    await runtimeGraph.runtime.dispose();
    final repository = TestPersistenceRepository(
      database: AppDatabase.test(db),
    );
    final complete = _localDurationTrack(
      '/library/native',
    ).copyWith(tags: ['second', 'first'], remoteMetadata: {'id': 9});
    await repository.upsertTracks([complete]);
    const rawJson = ' { "id" : 9 } ';
    await db.update('track_remote_metadata', {'remote_metadata_json': rawJson});
    runtimeGraph = createTestRuntimeGraph(
      notificationService: notificationService,
      persistenceRepository: repository,
      jsonDocumentStore: TestJsonDocumentStore(),
      skipPersistence: false,
    );
    await runtimeGraph.library.loadPersistedState();
    final track = runtimeGraph.library.library.single;
    expect(track.tags, isEmpty);
    final session = runtimeGraph.playback.createTrackSession(track);
    runtimeGraph.playbackCommands.handleNativeSnapshot(
      NativePlaybackSnapshot(
        sessionId: session.id,
        path: track.path,
        playing: false,
        playWhenReady: false,
        processingState: 'ready',
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
        duration: const Duration(seconds: 31),
      ),
    );
    // Serialize a read after the snapshot's field-scoped write.
    final stored = (await repository.loadAllTracks()).single;
    expect(stored.duration, const Duration(seconds: 31));
    expect(
      runtimeGraph.library.trackByPath(track.path)!.duration,
      stored.duration,
    );
    expect(stored.tags, ['second', 'first']);
    expect(
      (await db.query('track_remote_metadata')).single['remote_metadata_json'],
      rawJson,
    );
  });

  for (final single in [false, true]) {
    test(
      'cold startup file rename preserves deferred data ($single)',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'startup_rename_',
        );
        addTearDown(() => directory.delete(recursive: true));
        final folder = await Directory(
          path.join(directory.path, 'Old'),
        ).create();
        final audio = await File(
          path.join(folder.path, 'old.mp3'),
        ).writeAsBytes([1]);
        final original = MusicTrack(
          path: audio.path,
          displayName: 'Old',
          groupKey: folder.path,
          groupTitle: 'Old',
          groupSubtitle: folder.path,
          isSingle: single,
          tags: ['ordered', 'tags'],
          remoteMetadata: {'id': 9},
          duration: const Duration(seconds: 40),
          isFavorite: true,
        );
        await runtimeGraph.runtime.dispose();
        final repository = TestPersistenceRepository(
          database: AppDatabase.test(db),
        );
        await repository.upsertTracks([original]);
        const rawJson = ' { "id" : 9 } ';
        await db.update('track_remote_metadata', {
          'remote_metadata_json': rawJson,
        });
        runtimeGraph = createTestRuntimeGraph(
          notificationService: notificationService,
          persistenceRepository: repository,
          jsonDocumentStore: TestJsonDocumentStore(),
          skipPersistence: false,
        );
        await runtimeGraph.library.loadPersistedState();
        if (!single) {
          runtimeGraph.library.addWatchedFolder(folder.path, notify: false);
        }
        final light = runtimeGraph.library.library.single;
        expect(light.tags, isEmpty);
        final result =
            await AudioPathCoordinator(
              library: runtimeGraph.library,
              playback: runtimeGraph.playback,
            ).renameAudioDetailTargetToName(
              AudioDetail.empty(
                single
                    ? AudioDetailTarget.singleAudioFile(audio.path)
                    : AudioDetailTarget.libraryRootFolder(folder.path),
              ),
              'New',
            );
        expect(result.renamed, isTrue);
        final stored = (await repository.loadAllTracks()).single;
        expect(await File(stored.path).exists(), isTrue);
        expect(stored.tags, ['ordered', 'tags']);
        expect(stored.duration, const Duration(seconds: 40));
        expect(stored.isFavorite, isTrue);
        expect(
          (await db.query(
            'track_remote_metadata',
          )).single['remote_metadata_json'],
          rawJson,
        );
      },
    );
  }

  for (final excludedBeforeRename in [false, true]) {
    test(
      'renamed file exclusion survives persisted state reload ($excludedBeforeRename)',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'rename_exclusion_',
        );
        addTearDown(() => directory.delete(recursive: true));
        final audio = await File(
          path.join(directory.path, 'old.mp3'),
        ).writeAsBytes([1]);
        final track = MusicTrack(
          path: audio.path,
          displayName: 'old',
          groupKey: directory.path,
          groupTitle: 'Work',
          groupSubtitle: directory.path,
          isSingle: false,
        );
        final repository = TestPersistenceRepository(
          database: AppDatabase.test(db),
        );
        await runtimeGraph.runtime.dispose();
        runtimeGraph = createTestRuntimeGraph(
          notificationService: notificationService,
          persistenceRepository: repository,
          jsonDocumentStore: TestJsonDocumentStore(),
          skipPersistence: false,
        );
        final library = runtimeGraph.library;
        await library.beginLibraryBatch();
        library.addWatchedLibrary(directory.path, notify: false);
        library.recordLibraryEntriesForTracks(directory.path, [track]);
        library.addOrReplaceTracks([track]);
        await library.endLibraryBatch();

        if (excludedBeforeRename) {
          await library.removeTrack(audio.path);
          await library.flushPendingPersistence();
        }

        final newPath = await library.renameWorkEntryToName(
          libraryRootPath: directory.path,
          entryPath: audio.path,
          targetName: 'new',
          isMedia: true,
          isDirectory: false,
        );
        if (!excludedBeforeRename) await library.removeTrack(newPath);
        await Future<void>.delayed(Duration.zero);
        await library.flushPendingPersistence();
        await library.loadPersistedState();

        expect(library.isLibraryPathExcluded(directory.path, newPath), isTrue);
        final entries = library.libraryEntriesForLibrary(directory.path);
        expect(entries.where((entry) => entry.path == audio.path), isEmpty);
        expect(
          entries.singleWhere((entry) => entry.path == newPath).isExcluded,
          isTrue,
        );
        expect(library.trackByPath(newPath), isNull);
        final persistedEntries = await repository.loadLibraryEntries(
          directory.path,
        );
        expect(persistedEntries.single.path, newPath);
        expect(persistedEntries.single.isExcluded, isTrue);
      },
    );
  }

  for (final cancelled in [false, true]) {
    test(
      'refresh retains excluded entry batches and rolls them back on cancellation ($cancelled)',
      () async {
        const root = 'C:/library';
        const excludedFolder = '$root/excluded';
        const excludedPath = '$excludedFolder/new.mp3';
        final repository = TestPersistenceRepository(
          database: AppDatabase.test(db),
        );
        final library = LibraryFacade.create(
          databaseRepository: repository,
          jsonDocumentStore: TestJsonDocumentStore(),
        );
        addTearDown(library.dispose);
        library.addWatchedLibrary(root, notify: false);
        library.setLibraryFolderExcluded(root, excludedFolder, true);
        library.recordLibraryEntriesForTracks(
          root,
          const [],
          folderPaths: [excludedFolder],
          persist: false,
        );
        await repository.upsertLibraryEntries(
          library.libraryEntriesForLibrary(root),
        );
        final entriesBefore = library.libraryEntriesForLibrary(root).toList();
        final source = _JsonPreservationScanDataSource()
          ..configure(
            selectedPath: root,
            childFolders: [excludedFolder],
            tracks: [_scannedTrackForPath(excludedPath)],
            afterChunk: cancelled ? library.cancelScan : null,
          );
        await LibraryScannerService(dataSource: source).refreshWatchedFolders(
          provider: library,
          labels: const LibraryScanLabels(
            chooseMusicFolder: 'folder',
            chooseLibraryFolder: 'library',
            chooseAudioFiles: 'files',
            importedFiles: 'imported',
            manuallySelectedFiles: 'selected',
          ),
        );
        final entries = library.libraryEntriesForLibrary(root);
        if (cancelled) {
          expect(
            entries.map((entry) => entry.path),
            entriesBefore.map((entry) => entry.path),
          );
          expect(
            (await repository.loadLibraryEntries(
              root,
            )).map((entry) => entry.path),
            entriesBefore.map((entry) => entry.path),
          );
        } else {
          final excluded = entries.singleWhere(
            (entry) => PathMatcher.equalsNormalized(entry.path, excludedPath),
          );
          expect(excluded.isExcluded, isTrue);
          expect(
            (await repository.loadLibraryEntries(root)).any(
              (entry) => PathMatcher.equalsNormalized(entry.path, excludedPath),
            ),
            isTrue,
          );
          expect(library.trackByPath(excludedPath), isNull);
          await library.beginLibraryBatch();
          await library.clearLibraryExclusions(root);
          await library.endLibraryBatch();
          expect(library.trackByPath(excludedPath), isNotNull);
        }
      },
    );
  }

  test(
    'cancelled refresh preserves a native duration and concurrent deletion',
    () async {
      await runtimeGraph.runtime.dispose();
      const root = 'C:/library/cancel';
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final tracks = [
        _localDurationTrack(root, filename: 'existing.mp3'),
        _localDurationTrack(root, filename: 'deleted.mp3'),
      ];
      await repository.upsertTracks(tracks);
      runtimeGraph = createTestRuntimeGraph(
        notificationService: notificationService,
        persistenceRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
        skipPersistence: false,
      );
      final library = runtimeGraph.library;
      await library.loadPersistedState();
      library.addWatchedFolder(root, notify: false);
      final session = runtimeGraph.playback.createTrackSession(
        library.library.first,
      );
      late final Future<LibraryRemovalKind?> deletion;
      final source = _JsonPreservationScanDataSource()
        ..configure(
          selectedPath: root,
          tracks: tracks
              .map((track) => _scannedTrackForPath(track.path))
              .toList(),
          afterChunk: () {
            runtimeGraph.playbackCommands.handleNativeSnapshot(
              NativePlaybackSnapshot(
                sessionId: session.id,
                path: tracks.first.path,
                playing: false,
                playWhenReady: false,
                processingState: 'ready',
                position: Duration.zero,
                bufferedPosition: Duration.zero,
                volume: 1,
                boostGain: 1,
                channelSwapEnabled: false,
                duration: const Duration(seconds: 31),
              ),
            );
            deletion = library.removeTrack(tracks.last.path);
          },
        );
      final outcome = await LibraryScannerService(dataSource: source)
          .refreshWatchedFolders(
            provider: library,
            labels: const LibraryScanLabels(
              chooseMusicFolder: 'folder',
              chooseLibraryFolder: 'library',
              chooseAudioFiles: 'files',
              importedFiles: 'imported',
              manuallySelectedFiles: 'selected',
            ),
          );
      expect(outcome.code, LibraryScanOutcomeCode.cancelled);
      expect(await deletion, LibraryRemovalKind.folderAudioPermanent);
      final current = library.trackByPath(tracks.first.path)!;
      expect(current.displayName, tracks.first.displayName);
      expect(current.duration, const Duration(seconds: 31));
      expect(
        (await repository.loadTrackDetail(tracks.first.path))!.duration,
        current.duration,
      );
      expect(library.trackByPath(tracks.last.path), isNull);
      expect(await repository.loadTrackDetail(tracks.last.path), isNull);
    },
  );

  test(
    'failed standalone folder reimport retains exclusions without adding tracks',
    () async {
      final directory = await Directory.systemTemp.createTemp('reimport_');
      addTearDown(() => directory.delete(recursive: true));
      final root = directory.path;
      final excluded = _localDurationTrack(root, filename: 'excluded.mp3');
      final added = _localDurationTrack(root, filename: 'new.mp3');
      final library = runtimeGraph.library;
      library.configurePersistence(enabled: true);
      library.addWatchedFolder(root, notify: false);
      library.addTracks([excluded]);
      library.recordLibraryEntriesForTracks(root, [excluded]);
      await library.flushPendingPersistence();
      expect(
        await library.removeTrack(excluded.path),
        LibraryRemovalKind.folderAudioPermanent,
      );
      expect(library.trackByPath(excluded.path), isNull);
      final scanned = [
        _scannedTrackForPath(excluded.path),
        _scannedTrackForPath(added.path),
      ];
      const labels = LibraryScanLabels(
        chooseMusicFolder: 'folder',
        chooseLibraryFolder: 'library',
        chooseAudioFiles: 'files',
        importedFiles: 'imported',
        manuallySelectedFiles: 'selected',
      );
      final source = _JsonPreservationScanDataSource()
        ..configure(
          selectedPath: root,
          tracks: scanned,
          beforeChunk: () async {
            final entries = await library.databaseRepository.loadLibraryEntries(
              root,
            );
            expect(
              entries.singleWhere((entry) => entry.path == excluded.path)
                  .isExcluded,
              isTrue,
            );
          },
          afterChunk: () => db.execute('''
            CREATE TRIGGER reject_reimport BEFORE INSERT ON app_kv_settings
            WHEN NEW.key = 'group_order_v1'
            BEGIN SELECT RAISE(ABORT, 'reimport commit failed'); END;
          '''),
        );
      final scanner = LibraryScannerService(dataSource: source);
      await expectLater(
        scanner.addFolder(provider: library, labels: labels),
        throwsA(isA<DatabaseException>()),
      );

      expect(library.hasLibraryExclusions(root), isTrue);
      expect(library.trackByPath(excluded.path), isNull);
      expect(library.trackByPath(added.path), isNull);
      final stored = await library.databaseRepository.loadLibraryEntries(root);
      expect(
        stored.singleWhere((entry) => entry.path == excluded.path).isExcluded,
        isTrue,
      );
      expect(
        await library.databaseRepository.loadTrackDetail(excluded.path),
        isNull,
      );
      expect(
        await library.databaseRepository.loadTrackDetail(added.path),
        isNull,
      );
      await db.execute('DROP TRIGGER reject_reimport');
      source.configure(selectedPath: root, tracks: scanned);
      final retry = await scanner.addFolder(provider: library, labels: labels);
      expect(retry?.code, LibraryScanOutcomeCode.importAdded);
      expect(library.hasLibraryExclusions(root), isFalse);
      expect(library.trackByPath(excluded.path), isNotNull);
      expect(
        await library.databaseRepository.loadTrackDetail(added.path),
        isNotNull,
      );
    },
  );

  test(
    'failed refresh restores scan removals while retaining a duration write',
    () async {
      const root = 'C:/library/failure';
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      final kept = _localDurationTrack(root, filename: 'kept.mp3');
      final missing = _localDurationTrack(root, filename: 'missing.mp3');
      await repository.upsertTracks([kept, missing]);
      await library.loadPersistedState();
      library.addWatchedFolder(root, notify: false);
      library.recordLibraryEntriesForTracks(root, [
        kept,
        missing,
      ], persist: false);
      await repository.upsertLibraryEntries(
        library.libraryEntriesForLibrary(root),
      );
      await repository.loadAppSetting('watched_folders_v1');
      await db.execute('''
      CREATE TRIGGER reject_refresh AFTER DELETE ON tracks
      WHEN OLD.path LIKE '%missing.mp3'
      BEGIN SELECT RAISE(ABORT, 'refresh commit failed'); END;
    ''');
      final source = _JsonPreservationScanDataSource()
        ..configure(
          selectedPath: root,
          tracks: [_scannedTrackForPath(kept.path)],
          afterChunk: () => library.updateTrackDuration(
            kept.path,
            const Duration(seconds: 31),
          ),
        );
      await expectLater(
        LibraryScannerService(dataSource: source).refreshWatchedFolders(
          provider: library,
          labels: const LibraryScanLabels(
            chooseMusicFolder: 'folder',
            chooseLibraryFolder: 'library',
            chooseAudioFiles: 'files',
            importedFiles: 'imported',
            manuallySelectedFiles: 'selected',
          ),
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(library.trackByPath(kept.path)!.displayName, kept.displayName);
      expect(
        library.trackByPath(kept.path)!.duration,
        const Duration(seconds: 31),
      );
      expect(library.trackByPath(missing.path), isNotNull);
      expect(
        library.libraryEntriesForLibrary(root).where((entry) => entry.isTrack),
        hasLength(2),
      );
      final durable = await repository.loadTrackDetail(kept.path);
      expect(durable!.duration, const Duration(seconds: 31));
      expect(await repository.loadTrackDetail(missing.path), isNotNull);
    },
  );

  test(
    'staged refresh keeps group order and persists mixed track deltas',
    () async {
      const root = '/library/delta';
      final first = _localDurationTrack('$root/first', filename: 'one.mp3');
      final second = _localDurationTrack('$root/first', filename: 'two.mp3');
      final missing = _localDurationTrack('$root/removed', filename: 'one.mp3');
      final added = _localDurationTrack('$root/new', filename: 'one.mp3');
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      await library.loadPersistedState();
      await repository.upsertTracks([first, second, missing]);
      library.addTracks([first, second, missing], persist: false);
      final removed = <String>[];
      library.attachTrackRemovalHandler(removed.addAll);

      await library.beginStagedLibraryRefresh();
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: root,
        libraryRoot: root,
        tracks: [added],
        removeTrackPaths: [first.path, missing.path],
      );
      library.updateTrackDuration(second.path, const Duration(seconds: 12));
      await library.finishStagedLibraryRefresh();

      expect(library.activeGroupKeys, [second.groupKey, added.groupKey]);
      expect(removed, unorderedEquals([first.path, missing.path]));
      expect(await repository.loadTrackDetail(first.path), isNull);
      expect(await repository.loadTrackDetail(missing.path), isNull);
      expect(await repository.loadTrackDetail(added.path), isNotNull);
      expect(
        (await repository.loadTrackDetail(second.path))?.duration,
        const Duration(seconds: 12),
      );
    },
  );

  test(
    'cross-source cancellation restores scan removals and watched folders',
    () async {
      const root = 'C:/library/cross_source';
      const oldFolder = '$root/old';
      const newFolder = '$root/new';
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final kept = _localDurationTrack(oldFolder, filename: 'kept.mp3');
      final missing = _localDurationTrack(oldFolder, filename: 'missing.mp3');
      final added = _localDurationTrack(newFolder, filename: 'added.mp3');
      await repository.upsertTracks([kept, missing]);
      final library = LibraryFacade.create(
        databaseRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      addTearDown(library.dispose);
      await library.loadPersistedState();
      library.addWatchedFolder(oldFolder, notify: false);
      library.recordLibraryEntriesForTracks(root, [
        kept,
        missing,
      ], persist: false);
      await repository.upsertLibraryEntries(
        library.libraryEntriesForLibrary(root),
      );
      await library.beginStagedLibraryRefresh();
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: oldFolder,
        libraryRoot: root,
        tracks: [kept],
        removeTrackPaths: [missing.path],
        removeEntryPaths: [missing.path],
        removeWatchedFolders: [oldFolder],
        addWatchedFolders: [newFolder],
      );
      library.updateTrackDuration(kept.path, const Duration(seconds: 31));
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: newFolder,
        libraryRoot: root,
        tracks: [added],
        entryTracks: [added],
        folderPaths: [newFolder],
      );
      await library.finishStagedLibraryRefresh(commit: false);
      expect(library.watchedFolders.map(PathMatcher.normalize), [
        PathMatcher.normalize(oldFolder),
      ]);
      expect(
        library.trackByPath(kept.path)!.duration,
        const Duration(seconds: 31),
      );
      expect(library.trackByPath(missing.path), isNotNull);
      expect(library.trackByPath(added.path), isNull);
      expect(
        library
            .libraryEntriesForLibrary(root)
            .where((entry) => entry.isTrack)
            .map((entry) => PathMatcher.normalize(entry.path)),
        unorderedEquals([
          PathMatcher.normalize(kept.path),
          PathMatcher.normalize(missing.path),
        ]),
      );
      expect(
        (await repository.loadTrackDetail(kept.path))!.duration,
        const Duration(seconds: 31),
      );
      expect(await repository.loadTrackDetail(missing.path), isNotNull);
      expect(await repository.loadTrackDetail(added.path), isNull);
    },
  );

  for (final retryUnreadable in [false, true]) {
    test(
      retryUnreadable
          ? 'startup JSON migration retries unreadable documents after repair'
          : 'startup JSON migration restores metadata despite completed v2',
      () async {
        final work = await Directory.systemTemp.createTemp(
          'startup_json_repair_',
        );
        addTearDown(() => work.delete(recursive: true));
        final target = AudioDetailTarget.libraryRootFolder(work.path);
        final file = File(path.join(work.path, audioDetailDocumentName));
        final source = AudioDetail.empty(target).copyWith(
          rjCode: 'RJ123456',
          workTitle: 'Recovered work',
          circleName: 'Recovered circle',
          voiceActors: ['Recovered voice'],
          tags: ['Recovered tag'],
          releaseDate: DateTime.parse('2024-01-02T00:00:00.000Z'),
          salesCount: 200,
          rating: 4.8,
          createdAt: DateTime.parse('2024-01-01T00:00:00.000Z'),
          updatedAt: DateTime.parse('2024-01-03T00:00:00.000Z'),
        );
        final bytes = const AudioDetailJsonCodec().encodeNew(source);
        await file.writeAsBytes(
          retryUnreadable ? utf8.encode('{truncated') : bytes,
        );
        final repository = fixture.library.databaseRepository;
        final detailStore = TestPersistenceRepository(
          database: AppDatabase.test(db),
        );
        await repository.saveAppSetting(
          'audio_detail_document_read_only_import_v2',
          '1',
        );
        // Cover cache migration is unrelated and must not inspect user caches.
        await repository.saveAppSetting(
          'cover_artwork_cache_migration_v1',
          '1',
        );
        final oldCover = path.join(work.path, 'existing-cover.png');
        await detailStore.upsert(
          AudioDetail.empty(target).copyWith(
            cardCoverPath: oldCover,
            duration: const Duration(seconds: 45),
          ),
        );
        fixture.library.addWatchedFolder(work.path, notify: false);
        fixture.library.addTracks(
          [
            MusicTrack(
              path: path.join(work.path, 'track.mp3'),
              displayName: 'Track',
              groupKey: work.path,
              groupTitle: 'Work',
              groupSubtitle: work.path,
              isSingle: false,
              duration: const Duration(seconds: 45),
            ),
          ],
          persist: false,
        );
        await fixture.library.loadAudioDetail(target); // Seed the stale cache.
        fixture.library.schedulePostStartupMaintenance();

        if (retryUnreadable) {
          await _waitForLibrarySetting(
            repository,
            'backup_restore_authoritative_v1',
            '0',
          );
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(
            await repository.loadAppSetting(
              'audio_detail_document_read_only_import_v3',
            ),
            isNull,
          );
          expect(await file.readAsString(), '{truncated');
          expect((await detailStore.load(target))?.workTitle, isEmpty);
          await file.writeAsBytes(bytes, flush: true);
          // A subsequent startup maintenance run must retry the unmarked import.
          fixture.library.schedulePostStartupMaintenance();
        }
        await _waitForLibrarySetting(
          repository,
          'audio_detail_document_read_only_import_v3',
          '1',
        );
        for (final detail in [
          (await detailStore.load(target))!,
          (await fixture.library.loadAudioDetail(target)).detail,
        ]) {
          expect(detail.rjCode, source.rjCode);
          expect(detail.workTitle, source.workTitle);
          expect(detail.circleName, source.circleName);
          expect(detail.voiceActors, source.voiceActors);
          expect(detail.tags, source.tags);
          expect(detail.releaseDate?.toUtc(), source.releaseDate);
          expect(detail.salesCount, source.salesCount);
          expect(detail.rating, source.rating);
          expect(detail.createdAt?.toUtc(), source.createdAt);
          expect(detail.updatedAt?.toUtc(), source.updatedAt);
          expect(detail.cardCoverPath, oldCover);
          expect(detail.duration, const Duration(seconds: 45));
        }
        await fixture.library.backfillMissingLibraryDurations();
        expect(jsonDecode(await file.readAsString()), {
          ...jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
          'durationMs': const Duration(seconds: 45).inMilliseconds,
        });
      },
    );
  }

  test(
    'import persistence failure restores catalog and permits retry',
    () async {
      final repository = TestPersistenceRepository(
        database: AppDatabase.test(db),
      );
      final library = LibraryFacade.create(databaseRepository: repository);
      addTearDown(library.dispose);
      final source = _JsonPreservationScanDataSource()
        ..configure(
          selectedPath: '/new-library',
          childFolders: ['/new-library/work'],
          tracks: [_scannedTrackForPath('/new-library/work/01.mp3')],
        );
      final scanner = LibraryScannerService(dataSource: source);
      const labels = LibraryScanLabels(
        chooseMusicFolder: 'folder',
        chooseLibraryFolder: 'library',
        chooseAudioFiles: 'files',
        importedFiles: 'imported',
        manuallySelectedFiles: 'selected',
      );
      await db.execute('''
      CREATE TRIGGER reject_import_catalog BEFORE INSERT ON app_kv_settings
      WHEN NEW.key = 'watched_libraries_v1'
      BEGIN SELECT RAISE(ABORT, 'catalog failure'); END;
    ''');
      await expectLater(
        scanner.addLibrary(provider: library, labels: labels),
        throwsA(isA<DatabaseException>()),
      );
      expect(library.library, isEmpty);
      expect(library.watchedFolders, isEmpty);
      expect(library.watchedLibraries, isEmpty);
      expect(library.libraryEntriesForLibrary('/new-library'), isEmpty);
      expect(library.isScanning, isFalse);
      expect(await db.query('tracks'), isEmpty);
      expect(await db.query('library_entries'), isEmpty);
      expect(await repository.loadAppSetting('watched_libraries_v1'), isNull);
      await db.execute('DROP TRIGGER reject_import_catalog');
      final outcome = await scanner.addLibrary(
        provider: library,
        labels: labels,
      );
      expect(outcome?.code, LibraryScanOutcomeCode.libraryImported);
      final restored = LibraryFacade.create(databaseRepository: repository);
      addTearDown(restored.dispose);
      await restored.loadPersistedState();
      expect(restored.library, hasLength(1));
      expect(restored.watchedLibraries, [
        PathMatcher.normalize('/new-library'),
      ]);
      expect(restored.watchedFolders, ['/new-library/work']);
    },
  );

  test(
    'adding folders and libraries preserves every JSON file byte-for-byte',
    () async {
      const labels = LibraryScanLabels(
        chooseMusicFolder: 'folder',
        chooseLibraryFolder: 'library',
        chooseAudioFiles: 'files',
        importedFiles: 'imported',
        manuallySelectedFiles: 'selected',
      );
      final root = await Directory.systemTemp.createTemp(
        'library_scan_json_preservation_',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final standalone = await Directory(
        path.join(root.path, 'standalone'),
      ).create();
      final library = await Directory(path.join(root.path, 'library')).create();
      final work = await Directory(
        path.join(library.path, 'RJ123456 work'),
      ).create();
      final dataSource = _JsonPreservationScanDataSource();
      final coordinator = LibraryScanCoordinator(
        scanner: LibraryScannerService(dataSource: dataSource),
      );
      addTearDown(coordinator.dispose);

      Future<Map<File, List<int>>> seedJsonFiles(Directory folder) async {
        final target = AudioDetailTarget.libraryRootFolder(folder.path);
        final files = <File, List<int>>{
          File(
            path.join(folder.path, audioDetailDocumentName),
          ): const AudioDetailJsonCodec().encodeNew(
            AudioDetail.empty(target).copyWith(
              workTitle: 'Original metadata',
              voiceActors: const <String>['Original voice'],
              tags: const <String>['Original tag'],
            ),
          ),
          File(path.join(folder.path, 'third-party.JSON')): utf8.encode(
            '{\r\n  "preserve": true\r\n}\r\n',
          ),
        };
        for (final entry in files.entries) {
          await entry.key.writeAsBytes(entry.value, flush: true);
        }
        return files;
      }

      Future<void> expectUnchanged(Map<File, List<int>> files) async {
        for (final entry in files.entries) {
          expect(await entry.key.readAsBytes(), entry.value);
        }
      }

      final standaloneJson = await seedJsonFiles(standalone);
      dataSource.configure(
        selectedPath: standalone.path,
        tracks: <ScannedTrack>[
          _scannedTrackForPath(path.join(standalone.path, 'track.mp3')),
        ],
      );
      await coordinator.importFolder(
        catalog: runtimeGraph.library,
        labels: labels,
      );
      await pumpEventQueue();
      await expectUnchanged(standaloneJson);

      final workJson = await seedJsonFiles(work);
      dataSource.configure(
        selectedPath: library.path,
        childFolders: <String>[work.path],
        tracks: <ScannedTrack>[
          _scannedTrackForPath(path.join(work.path, 'track.mp3')),
        ],
      );
      await coordinator.importLibrary(
        catalog: runtimeGraph.library,
        labels: labels,
      );
      await pumpEventQueue();
      await expectUnchanged(workJson);
      final imported = await runtimeGraph.library.loadAudioDetail(
        AudioDetailTarget.libraryRootFolder(work.path),
      );
      expect(imported.detail.workTitle, 'Original metadata');
      expect(imported.detail.voiceActors, <String>['Original voice']);
      expect(imported.detail.tags, <String>['Original tag']);
    },
  );

  test('missing folder durations include every audio track', () async {
    final folder = await Directory.systemTemp.createTemp(
      'folder_duration_sum_',
    );
    addTearDown(() async {
      if (await folder.exists()) {
        await folder.delete(recursive: true);
      }
    });
    final firstPath = path.join(folder.path, '01.mp3');
    final secondFolder = path.join(folder.path, 'disc-1');
    final thirdFolder = path.join(secondFolder, 'bonus');
    final secondPath = path.join(secondFolder, '02.flac');
    final thirdPath = path.join(thirdFolder, '03.mp4');
    final tracks = <MusicTrack>[
      MusicTrack(
        path: firstPath,
        displayName: '01',
        groupKey: folder.path,
        groupTitle: 'Work',
        groupSubtitle: folder.path,
        isSingle: false,
        duration: const Duration(minutes: 1),
      ),
      MusicTrack(
        path: secondPath,
        displayName: '02',
        groupKey: secondFolder,
        groupTitle: 'disc-1',
        groupSubtitle: secondFolder,
        isSingle: false,
      ),
      MusicTrack(
        path: thirdPath,
        displayName: '03',
        groupKey: thirdFolder,
        groupTitle: 'bonus',
        groupSubtitle: thirdFolder,
        isSingle: false,
        isVideo: true,
      ),
    ];
    runtimeGraph.library.addWatchedFolder(folder.path, notify: false);
    runtimeGraph.library.addTracks(tracks, persist: false);

    final requestedPaths = <String>[];
    var activeDurationReads = 0;
    var peakDurationReads = 0;
    final duration = await runtimeGraph.library.calculateMissingLibraryDuration(
      folder.path,
      durationReader: (trackPath) async {
        requestedPaths.add(trackPath);
        activeDurationReads++;
        if (activeDurationReads > peakDurationReads) {
          peakDurationReads = activeDurationReads;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        activeDurationReads--;
        return trackPath == secondPath
            ? const Duration(minutes: 2)
            : const Duration(minutes: 3);
      },
    );

    expect(requestedPaths, <String>[secondPath, thirdPath]);
    expect(peakDurationReads, 2);
    expect(duration, const Duration(minutes: 6));
    expect(
      runtimeGraph.library.trackByPath(secondPath)?.duration,
      const Duration(minutes: 2),
    );
    expect(
      runtimeGraph.library.trackByPath(thirdPath)?.duration,
      const Duration(minutes: 3),
    );

    final unreadablePath = path.join(thirdFolder, '04.ogg');
    runtimeGraph.library.addTracks(
      <MusicTrack>[
        MusicTrack(
          path: unreadablePath,
          displayName: '04',
          groupKey: thirdFolder,
          groupTitle: 'bonus',
          groupSubtitle: thirdFolder,
          isSingle: false,
        ),
      ],
      persist: false,
    );
    final retryPaths = <String>[];
    final incompleteDuration = await runtimeGraph.library
        .calculateMissingLibraryDuration(
          folder.path,
          durationReader: (trackPath) async {
            retryPaths.add(trackPath);
            return null;
          },
        );
    expect(retryPaths, <String>[unreadablePath]);
    expect(incompleteDuration, isNull);

    const contentRoot =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic::Work';
    const contentTrackPath =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic/'
        'document/primary%3AMusic%2FWork%2FDisc%2F05.m4a';
    runtimeGraph.library.addWatchedFolder(contentRoot, notify: false);
    runtimeGraph.library.addTracks(
      <MusicTrack>[
        MusicTrack(
          path: contentTrackPath,
          displayName: '05',
          groupKey: '$contentRoot/Disc',
          groupTitle: 'Disc',
          groupSubtitle: 'Work/Disc',
          isSingle: false,
        ),
      ],
      persist: false,
    );
    final contentDuration = await runtimeGraph.library
        .calculateMissingLibraryDuration(
          contentRoot,
          durationReader: (trackPath) async =>
              trackPath == contentTrackPath ? const Duration(minutes: 5) : null,
        );
    expect(contentDuration, const Duration(minutes: 5));
  });

  test(
    'duration backfill only adds duration to a richer local detail backup',
    () async {
      final workFolder = await Directory.systemTemp.createTemp(
        'detail_duration_backup_race_',
      );
      addTearDown(() async {
        if (await workFolder.exists()) {
          await workFolder.delete(recursive: true);
        }
      });
      final trackPath = path.join(workFolder.path, '01.mp3');
      final target = AudioDetailTarget.libraryRootFolder(workFolder.path);
      runtimeGraph.library.addWatchedFolder(workFolder.path, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: workFolder.path,
            groupTitle: 'Work',
            groupSubtitle: workFolder.path,
            isSingle: false,
          ),
        ],
        persist: false,
      );

      await runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(target).copyWith(
          rjCode: 'RJ123456',
          workTitle: 'Original title',
          circleName: 'Original circle',
        ),
      );
      final backupFile = File(
        path.join(workFolder.path, audioDetailDocumentName),
      );
      final originalBackup = await backupFile.readAsString();
      final thirdPartyJson = File(
        path.join(workFolder.path, 'third-party.json'),
      );
      const originalThirdPartyJson = '{"keep":"this exact content"}\n';
      await thirdPartyJson.writeAsString(originalThirdPartyJson, flush: true);
      await db.delete('audio_details');
      await (runtimeGraph.library.databaseRepository as AudioDetailStore)
          .upsert(
            AudioDetail.empty(target).copyWith(
              createdAt: DateTime.utc(2026, 7, 26, 10),
              updatedAt: DateTime.utc(2026, 7, 26, 10, 1),
            ),
          );
      runtimeGraph.library.detailCacheService.clear();

      await runtimeGraph.library.backfillMissingLibraryDurations(
        durationReader: (_) async => const Duration(minutes: 2),
      );

      expect(jsonDecode(await backupFile.readAsString()), {
        ...jsonDecode(originalBackup) as Map<String, dynamic>,
        'durationMs': const Duration(minutes: 2).inMilliseconds,
      });
      expect(await thirdPartyJson.readAsString(), originalThirdPartyJson);
      expect(
        (await (runtimeGraph.library.databaseRepository as AudioDetailStore)
                .load(target))
            ?.duration,
        const Duration(minutes: 2),
      );
    },
  );

  test('missing duration is resolved for a single video file', () async {
    final directory = await Directory.systemTemp.createTemp(
      'single_video_duration_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final videoPath = path.join(directory.path, 'standalone-video.mp4');
    runtimeGraph.library.addTracks(
      <MusicTrack>[
        MusicTrack(
          path: videoPath,
          displayName: 'standalone-video',
          groupKey: directory.path,
          groupTitle: 'standalone-video',
          groupSubtitle: directory.path,
          isSingle: true,
          isVideo: true,
        ),
      ],
      persist: false,
    );

    final requestedPaths = <String>[];
    // Windows paths ignore case; Android and Linux paths retain it.
    final targetPath = Platform.isWindows
        ? videoPath.toUpperCase()
        : path.join(directory.path, '.', 'standalone-video.mp4');
    final duration = await runtimeGraph.library.calculateMissingLibraryDuration(
      targetPath,
      durationReader: (trackPath) async {
        requestedPaths.add(trackPath);
        return const Duration(minutes: 7, seconds: 12);
      },
    );

    expect(requestedPaths, <String>[videoPath]);
    expect(duration, const Duration(minutes: 7, seconds: 12));
    expect(
      runtimeGraph.library.trackByPath(videoPath)?.duration,
      const Duration(minutes: 7, seconds: 12),
    );
    final target = AudioDetailTarget.singleAudioFile(videoPath);
    expect(
      (await runtimeGraph.library.loadAudioDetail(target)).detail.duration,
      duration,
    );
    expect(
      const AudioDetailJsonCodec()
          .decode(
            await File(
              path.join(directory.path, audioDetailDocumentName),
            ).readAsBytes(),
            target,
          )
          .duration,
      duration,
    );
  });

  test(
    'library duration backfill persists work and single details to database and JSON',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'library_duration_backfill_',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final workDir = await Directory(path.join(root.path, 'work')).create();
      final singlesDir = await Directory(
        path.join(root.path, 'singles'),
      ).create();
      final firstPath = path.join(workDir.path, '01.mp3');
      final secondPath = path.join(workDir.path, '02.flac');
      final singlePath = path.join(singlesDir.path, 'standalone.m4a');
      runtimeGraph.library.addWatchedFolder(workDir.path, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: firstPath,
            displayName: '01',
            groupKey: workDir.path,
            groupTitle: 'Work',
            groupSubtitle: workDir.path,
            isSingle: false,
          ),
          MusicTrack(
            path: secondPath,
            displayName: '02',
            groupKey: workDir.path,
            groupTitle: 'Work',
            groupSubtitle: workDir.path,
            isSingle: false,
          ),
          MusicTrack(
            path: singlePath,
            displayName: 'standalone',
            groupKey: singlesDir.path,
            groupTitle: 'standalone',
            groupSubtitle: singlesDir.path,
            isSingle: true,
          ),
        ],
        persist: false,
      );

      await runtimeGraph.library.backfillMissingLibraryDurations(
        durationReader: (trackPath) async => switch (trackPath) {
          final value when value == firstPath => const Duration(minutes: 1),
          final value when value == secondPath => const Duration(minutes: 2),
          final value when value == singlePath => const Duration(seconds: 45),
          _ => null,
        },
      );

      final workTarget = AudioDetailTarget.libraryRootFolder(workDir.path);
      final singleTarget = AudioDetailTarget.singleAudioFile(singlePath);
      expect(
        (await runtimeGraph.library.loadAudioDetail(
          workTarget,
        )).detail.duration,
        const Duration(minutes: 3),
      );
      expect(
        (await runtimeGraph.library.loadAudioDetail(
          singleTarget,
        )).detail.duration,
        const Duration(seconds: 45),
      );

      final databaseRows = await db.query(
        'audio_details',
        columns: <String>['target_path', 'duration_ms'],
      );
      expect(
        databaseRows,
        contains(
          isA<Map<String, Object?>>()
              .having((row) => row['target_path'], 'target path', workDir.path)
              .having(
                (row) => row['duration_ms'],
                'duration',
                const Duration(minutes: 3).inMilliseconds,
              ),
        ),
      );
      expect(
        databaseRows,
        contains(
          isA<Map<String, Object?>>()
              .having((row) => row['target_path'], 'target path', singlePath)
              .having(
                (row) => row['duration_ms'],
                'duration',
                const Duration(seconds: 45).inMilliseconds,
              ),
        ),
      );

      const codec = AudioDetailJsonCodec();
      expect(
        codec
            .decode(
              await File(
                path.join(workDir.path, audioDetailDocumentName),
              ).readAsBytes(),
              workTarget,
            )
            .duration,
        const Duration(minutes: 3),
      );
      expect(
        codec
            .decode(
              await File(
                path.join(singlesDir.path, audioDetailDocumentName),
              ).readAsBytes(),
              singleTarget,
            )
            .duration,
        const Duration(seconds: 45),
      );
      runtimeGraph.library.detailCacheService.clear();
      expect(
        (await runtimeGraph.library.loadAudioDetail(
          singleTarget,
        )).detail.duration,
        const Duration(seconds: 45),
      );
    },
  );

  test(
    'duration backfill persists bounded batches before probing later works',
    () async {
      final root = await Directory.systemTemp.createTemp('duration_batch_');
      addTearDown(() => root.delete(recursive: true));
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final library = LibraryFacade.create(databaseRepository: repository)
        ..configurePersistence(enabled: false);
      addTearDown(library.dispose);
      final tracks = <MusicTrack>[];
      for (var index = 0; index < 70; index++) {
        final work = await Directory(
          path.join(root.path, 'work_$index'),
        ).create();
        library.addWatchedFolder(work.path, notify: false);
        tracks.add(_localDurationTrack(work.path));
      }
      library.addTracks(tracks, persist: false);
      final beforeRevision = library.structureRevision;
      var publications = 0;
      final subscription = library.states.listen((_) => publications++);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      publications = 0;
      var active = 0;
      var peak = 0;
      var probes = 0;
      int? persistedBeforeNextBatch;

      await library.backfillMissingLibraryDurations(
        durationReader: (_) async {
          probes++;
          if (probes == 65) {
            persistedBeforeNextBatch =
                repository.updatedDurationTrackPaths.length;
          }
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(Duration.zero);
          active--;
          return const Duration(minutes: 2);
        },
      );
      await Future<void>.delayed(Duration.zero);

      expect(probes, 70);
      expect(peak, backgroundProbeConcurrency);
      expect(persistedBeforeNextBatch, 64);
      expect(repository.updateDurationsCallCount, 2);
      expect(
        repository.updatedDurationTrackPaths,
        tracks.map((track) => track.path),
      );
      expect(library.structureRevision, beforeRevision + 1);
      expect(publications, 1);
      expect(library.state.detailRevision, library.detailCacheService.revision);
      for (final track in tracks) {
        final target = library.audioDetailTargetForTrack(track);
        expect(
          (await repository.load(target))?.duration,
          const Duration(minutes: 2),
        );
      }
    },
  );

  test(
    'duration backfill retains edits and deletions and isolates probe failures',
    () async {
      final root = await Directory.systemTemp.createTemp('duration_live_');
      addTearDown(() => root.delete(recursive: true));
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final library = LibraryFacade.create(databaseRepository: repository)
        ..configurePersistence(enabled: false);
      addTearDown(library.dispose);
      final tracks = <MusicTrack>[];
      for (final name in ['edited', 'deleted', 'resolved', 'failed']) {
        final work = await Directory(path.join(root.path, name)).create();
        library.addWatchedFolder(work.path, notify: false);
        tracks.add(_localDurationTrack(work.path));
      }
      library.addTracks(
        [
          ...tracks,
          _localDurationTrack(
            tracks.first.groupKey,
            filename: 'known.mp3',
          ).copyWith(duration: const Duration(minutes: 1)),
        ],
        persist: false,
      );
      final started = Completer<void>();
      final release = Completer<void>();
      final backfill = library.backfillMissingLibraryDurations(
        durationReader: (trackPath) async {
          if (trackPath == tracks.first.path) started.complete();
          await release.future;
          if (trackPath == tracks.last.path) {
            throw StateError('unreadable media');
          }
          return const Duration(minutes: 2);
        },
      );
      await started.future;
      library.addOrReplaceTracks(
        [
          tracks.first.copyWith(
            isFavorite: true,
            duration: const Duration(minutes: 9),
          ),
        ],
        persist: false,
        mergeExistingState: false,
      );
      library.removeTracksByPath([tracks[1].path]);
      release.complete();
      await backfill;

      expect(library.trackByPath(tracks.first.path)?.isFavorite, isTrue);
      expect(
        library.trackByPath(tracks.first.path)?.duration,
        const Duration(minutes: 9),
      );
      expect(library.trackByPath(tracks[1].path), isNull);
      expect(repository.updatedDurationTrackPaths, [tracks[2].path]);
      expect(
        (await repository.load(
          library.audioDetailTargetForTrack(tracks.first),
        ))?.duration,
        const Duration(minutes: 10),
      );
      expect(
        (await repository.load(
          library.audioDetailTargetForTrack(tracks[2]),
        ))?.duration,
        const Duration(minutes: 2),
      );
      for (final track in [tracks[1], tracks[3]]) {
        expect(
          (await repository.load(
            library.audioDetailTargetForTrack(track),
          ))?.duration,
          isNull,
        );
        expect(
          await File(
            path.join(track.groupKey, audioDetailDocumentName),
          ).exists(),
          isFalse,
        );
      }
    },
  );

  test(
    'duration backfill publishes completed details after a later save fails',
    () async {
      final root = await Directory.systemTemp.createTemp('duration_partial_');
      addTearDown(() => root.delete(recursive: true));
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final library = LibraryFacade.create(databaseRepository: repository)
        ..configurePersistence(enabled: false);
      addTearDown(library.dispose);
      final tracks = <MusicTrack>[];
      for (var index = 0; index < 2; index++) {
        final work = await Directory(
          path.join(root.path, 'work_$index'),
        ).create();
        library.addWatchedFolder(work.path, notify: false);
        tracks.add(_localDurationTrack(work.path));
      }
      library.addTracks(tracks, persist: false);
      repository.failingDetailPath = tracks.last.groupKey;
      final beforeRevision = library.structureRevision;
      var publications = 0;
      final subscription = library.states.listen((_) => publications++);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      publications = 0;

      await expectLater(
        library.backfillMissingLibraryDurations(
          durationReader: (_) async => const Duration(minutes: 2),
        ),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);

      expect(repository.updateDurationsCallCount, 1);
      expect(library.state.structureRevision, beforeRevision + 1);
      expect(library.state.detailRevision, 1);
      expect(publications, 1);
      expect(
        (await repository.load(
          library.audioDetailTargetForTrack(tracks.first),
        ))?.duration,
        const Duration(minutes: 2),
      );
      expect(
        (await repository.load(
          library.audioDetailTargetForTrack(tracks.last),
        ))?.duration,
        isNull,
      );
    },
  );

  test(
    'duration backfill repeats when a new work is added during probing',
    () async {
      final root = await Directory.systemTemp.createTemp('duration_repeat_');
      addTearDown(() => root.delete(recursive: true));
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final library = LibraryFacade.create(databaseRepository: repository)
        ..configurePersistence(enabled: false);
      addTearDown(library.dispose);
      final first = await Directory(path.join(root.path, 'first')).create();
      final later = await Directory(path.join(root.path, 'later')).create();
      library.addWatchedFolder(first.path, notify: false);
      library.addWatchedFolder(later.path, notify: false);
      final firstTrack = _localDurationTrack(first.path);
      final laterTrack = _localDurationTrack(later.path);
      library.addTracks([firstTrack], persist: false);
      final started = Completer<void>();
      final release = Completer<void>();
      final requestedPaths = <String>[];
      final backfill = library.backfillMissingLibraryDurations(
        durationReader: (trackPath) async {
          requestedPaths.add(trackPath);
          if (trackPath == firstTrack.path) {
            started.complete();
            await release.future;
          }
          return const Duration(minutes: 2);
        },
      );
      await started.future;
      library.addTracks([laterTrack], persist: false);
      final repeated = library.backfillMissingLibraryDurations(
        durationReader: (_) async =>
            throw StateError('must use in-flight reader'),
      );
      expect(identical(repeated, backfill), isTrue);
      release.complete();
      await backfill;

      expect(requestedPaths, [firstTrack.path, laterTrack.path]);
      expect(repository.updateDurationsCallCount, 2);
      for (final track in [firstTrack, laterTrack]) {
        expect(
          (await repository.load(
            library.audioDetailTargetForTrack(track),
          ))?.duration,
          const Duration(minutes: 2),
        );
      }
    },
  );

  test(
    'duration backfill fills track data without overwriting work duration',
    () async {
      final workDir = await Directory.systemTemp.createTemp(
        'library_duration_existing_detail_',
      );
      addTearDown(() async {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      });
      final trackPath = path.join(workDir.path, '01.mp3');
      runtimeGraph.library.addWatchedFolder(workDir.path, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: workDir.path,
            groupTitle: 'Work',
            groupSubtitle: workDir.path,
            isSingle: false,
          ),
        ],
        persist: false,
      );
      final target = AudioDetailTarget.libraryRootFolder(workDir.path);
      await runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(
          target,
        ).copyWith(duration: const Duration(minutes: 9)),
      );

      final requestedPaths = <String>[];
      await runtimeGraph.library.backfillMissingLibraryDurations(
        durationReader: (path) async {
          requestedPaths.add(path);
          return const Duration(minutes: 2);
        },
      );

      expect(requestedPaths, <String>[trackPath]);
      expect(
        runtimeGraph.library.trackByPath(trackPath)?.duration,
        const Duration(minutes: 2),
      );
      expect(
        (await runtimeGraph.library.loadAudioDetail(target)).detail.duration,
        const Duration(minutes: 9),
      );
    },
  );

  test(
    'known database duration creates missing JSON without probing again',
    () async {
      final work = await Directory.systemTemp.createTemp(
        'known_duration_json_',
      );
      addTearDown(() => work.delete(recursive: true));
      final target = AudioDetailTarget.libraryRootFolder(work.path);
      runtimeGraph.library.addWatchedFolder(work.path, notify: false);
      runtimeGraph.library.addTracks(
        [
          MusicTrack(
            path: path.join(work.path, 'audio.mp3'),
            displayName: 'Audio',
            groupKey: work.path,
            groupTitle: 'Work',
            groupSubtitle: '',
            isSingle: false,
            duration: const Duration(minutes: 2),
          ),
        ],
        persist: false,
      );
      await (runtimeGraph.library.databaseRepository as AudioDetailStore)
          .upsert(
            AudioDetail.empty(
              target,
            ).copyWith(duration: const Duration(minutes: 9)),
          );
      var probes = 0;
      Future<Duration?> readDuration(String _) async {
        probes++;
        return const Duration(minutes: 2);
      }

      await runtimeGraph.library.backfillMissingLibraryDurations(
        durationReader: readDuration,
      );
      final file = File(path.join(work.path, audioDetailDocumentName));
      final bytes = await file.readAsBytes();
      expect(
        const AudioDetailJsonCodec().decode(bytes, target).duration,
        const Duration(minutes: 9),
      );
      final revision = runtimeGraph.library.detailCacheService.revision;
      final structureRevision = runtimeGraph.library.structureRevision;
      var publications = 0;
      final subscription = runtimeGraph.library.states.listen(
        (_) => publications++,
      );
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      publications = 0;
      await runtimeGraph.library.backfillMissingLibraryDurations(
        durationReader: readDuration,
      );
      await Future<void>.delayed(Duration.zero);
      expect(probes, 0);
      expect(await file.readAsBytes(), bytes);
      expect(runtimeGraph.library.detailCacheService.revision, revision);
      expect(runtimeGraph.library.structureRevision, structureRevision);
      expect(publications, 0);
    },
  );

  test(
    'duration backfill reuses synchronized documents after reopening the library',
    () async {
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final documents = _CountingJsonDocumentStore();
      const folder = '/library/complete';
      final track = _localDurationTrack(
        folder,
      ).copyWith(duration: const Duration(minutes: 2));
      final target = AudioDetailTarget.libraryRootFolder(folder);
      LibraryFacade openLibrary() {
        final library = LibraryFacade.create(
          databaseRepository: repository,
          jsonDocumentStore: documents,
        )..configurePersistence(enabled: false);
        addTearDown(library.dispose);
        library.addWatchedFolder(folder, notify: false);
        library.addTracks([track], persist: false);
        return library;
      }

      await repository.upsert(
        AudioDetail.empty(
          target,
        ).copyWith(duration: const Duration(minutes: 3)),
      );
      final library = openLibrary();
      expect(library.audioDetailTargetForTrack(track), target);
      await library.backfillMissingLibraryDurations();
      expect(repository.detailBatchLoadCount, 1);
      expect(repository.detailLoadCount, 1);
      expect(repository.labelLoadCount, 1);
      expect(documents.readCount, 1);
      expect(documents.writeCount, 1);

      await library.backfillMissingLibraryDurations();
      expect(repository.detailBatchLoadCount, 1);
      expect(repository.detailLoadCount, 1);
      expect(repository.labelLoadCount, 1);
      expect(documents.readCount, 1);
      expect(documents.writeCount, 1);

      final reopened = openLibrary();
      await reopened.backfillMissingLibraryDurations();
      expect(repository.detailBatchLoadCount, 2);
      expect(repository.detailLoadCount, 1);
      expect(repository.labelLoadCount, 1);
      expect(documents.readCount, 1);
      expect(documents.writeCount, 1);
    },
  );

  test(
    'duration backfill negative-caches unresolved probes by file fingerprint',
    () async {
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      const folder = '/negative-cache-work';
      const trackPath = '$folder/broken.mp3';
      final initialTime = DateTime.utc(2026);
      final updatedTime = DateTime.utc(2026, 2);

      LibraryFacade openLibrary(MusicTrack track) {
        final library = LibraryFacade.create(
          databaseRepository: repository,
          jsonDocumentStore: TestJsonDocumentStore(),
        );
        addTearDown(library.dispose);
        library.addWatchedFolder(folder, notify: false);
        library.addTracks([track], persist: false);
        return library;
      }

      var probeCalls = 0;
      final firstTrack = MusicTrack(
        path: trackPath,
        displayName: 'broken',
        groupKey: folder,
        groupTitle: 'negative-cache-work',
        groupSubtitle: folder,
        isSingle: false,
        fileSizeBytes: 1024,
        modifiedAt: initialTime,
      );
      final library = openLibrary(firstTrack);
      await library.backfillMissingLibraryDurations(
        durationReader: (_) async {
          probeCalls++;
          return null;
        },
      );
      expect(probeCalls, 1);

      // Re-running with unchanged file fingerprint skips probing.
      await library.backfillMissingLibraryDurations(
        durationReader: (_) async {
          probeCalls++;
          return const Duration(seconds: 30);
        },
      );
      expect(probeCalls, 1);

      // Reopening with the same fingerprint still skips probing.
      final reopened = openLibrary(firstTrack);
      await reopened.backfillMissingLibraryDurations(
        durationReader: (_) async {
          probeCalls++;
          return const Duration(seconds: 30);
        },
      );
      expect(probeCalls, 1);

      // When the file changes on disk (size/mtime), backfill probes again.
      final modifiedTrack = MusicTrack(
        path: trackPath,
        displayName: 'broken',
        groupKey: folder,
        groupTitle: 'negative-cache-work',
        groupSubtitle: folder,
        isSingle: false,
        fileSizeBytes: 2048,
        modifiedAt: updatedTime,
      );
      final afterModify = openLibrary(modifiedTrack);
      await afterModify.backfillMissingLibraryDurations(
        durationReader: (_) async {
          probeCalls++;
          return const Duration(seconds: 45);
        },
      );
      expect(probeCalls, 2);
      expect(
        afterModify.trackByPath(trackPath)?.duration,
        const Duration(seconds: 45),
      );
    },
  );

  for (final authoritative in [false, true]) {
    test(
      'duration backfill reuses snapshots beyond LRU capacity when authoritative=$authoritative',
      () async {
        final repository = _CountingTestPersistenceRepository(
          AppDatabase.test(db),
        );
        final documents = _CountingJsonDocumentStore();
        final detailCache = AudioDetailCacheService(
          repository: AudioDetailRepository(
            databaseRepository: repository,
            jsonDocumentStore: documents,
          ),
          maxResolvedEntries: 2,
        );
        final library = LibraryFacade.create(
          databaseRepository: repository,
          detailCacheService: detailCache,
        )..configurePersistence(enabled: false);
        addTearDown(library.dispose);
        final tracks = [
          for (var index = 0; index < 5; index++)
            _localDurationTrack('/library/lru_work_$index'),
        ];
        for (final track in tracks) {
          library.addWatchedFolder(track.groupKey, notify: false);
        }
        library.addTracks(tracks, persist: false);
        final importedTarget = library.audioDetailTargetForTrack(tracks.first);
        await repository.saveAppSetting(
          'backup_restore_authoritative_v1',
          authoritative ? '1' : '0',
        );
        if (!authoritative) {
          await documents.write(
            location: JsonDocumentLocation.folderChild(
              folder: importedTarget.targetPath,
              name: audioDetailDocumentName,
            ),
            bytes: const AudioDetailJsonCodec().encodeNew(
              AudioDetail.empty(importedTarget).copyWith(
                workTitle: 'Imported work',
                duration: const Duration(minutes: 7),
              ),
            ),
            mode: JsonDocumentWriteMode.createIfAbsent,
          );
        }

        await library.backfillMissingLibraryDurations(
          durationReader: (_) async => null,
        );

        expect(repository.detailBatchLoadCount, authoritative ? 1 : 2);
        expect(repository.detailLoadCount, 0);
        expect(documents.readCount, authoritative ? 0 : 6);
        final imported = await repository.load(importedTarget);
        expect(imported?.workTitle, authoritative ? null : 'Imported work');
        expect(
          imported?.duration,
          authoritative ? null : const Duration(minutes: 7),
        );
        for (final track in tracks.skip(1)) {
          expect(
            await repository.load(library.audioDetailTargetForTrack(track)),
            isNull,
          );
        }
      },
    );
  }

  test(
    'duration backfill preserves a concurrent edit after snapshot cache eviction',
    () async {
      final repository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      final documents = _CountingJsonDocumentStore();
      final detailCache = AudioDetailCacheService(
        repository: AudioDetailRepository(
          databaseRepository: repository,
          jsonDocumentStore: documents,
        ),
        maxResolvedEntries: 1,
      );
      final library = LibraryFacade.create(
        databaseRepository: repository,
        detailCacheService: detailCache,
      )..configurePersistence(enabled: false);
      addTearDown(library.dispose);
      final tracks = [
        for (var index = 0; index < 3; index++)
          _localDurationTrack('/library/evicted_edit_$index'),
      ];
      for (final track in tracks) {
        library.addWatchedFolder(track.groupKey, notify: false);
      }
      library.addTracks(tracks, persist: false);
      await repository.saveAppSetting('backup_restore_authoritative_v1', '1');
      final started = Completer<void>();
      final release = Completer<void>();
      final backfill = library.backfillMissingLibraryDurations(
        durationReader: (_) async {
          if (!started.isCompleted) started.complete();
          await release.future;
          return const Duration(minutes: 2);
        },
      );
      await started.future;
      final target = library.audioDetailTargetForTrack(tracks.first);
      await library.saveAudioDetail(
        AudioDetail.empty(target).copyWith(
          workTitle: 'Concurrent edit',
          duration: const Duration(minutes: 9),
        ),
      );
      detailCache.clear();
      release.complete();
      await backfill;

      final saved = await repository.load(target);
      expect(saved?.workTitle, 'Concurrent edit');
      expect(saved?.duration, const Duration(minutes: 9));
      final document = await documents.read(
        JsonDocumentLocation.folderChild(
          folder: target.targetPath,
          name: audioDetailDocumentName,
        ),
      );
      final exported = const AudioDetailJsonCodec().decode(
        document.snapshot!.bytes,
        target,
      );
      expect(exported.workTitle, 'Concurrent edit');
      expect(exported.duration, const Duration(minutes: 9));
    },
  );

  for (final importing in [false, true]) {
    test(
      'duration maintenance yields between ${importing ? 'import batches' : 'documents'}',
      () async {
        final repository = _CountingTestPersistenceRepository(
          AppDatabase.test(db),
        );
        final documents = _CountingJsonDocumentStore();
        final service = LibraryService();
        final library = LibraryFacade.create(
          databaseRepository: repository,
          jsonDocumentStore: documents,
          service: service,
        )..configurePersistence(enabled: false);
        addTearDown(library.dispose);
        for (var index = 0; index < (importing ? 33 : 5); index++) {
          final folder = '/library/checkpoint_$index';
          final track = _localDurationTrack(
            folder,
          ).copyWith(duration: const Duration(minutes: 2));
          await repository.upsert(
            AudioDetail.empty(
              AudioDetailTarget.libraryRootFolder(folder),
            ).copyWith(workTitle: 'Work', duration: const Duration(minutes: 2)),
          );
          library.addWatchedFolder(folder, notify: false);
          library.addTracks([track], persist: false);
        }
        final metadata = LibraryMetadataCoordinator(
          databaseRepository: repository,
          detailCacheService: library.detailCacheService,
          metadataService: library.metadataService,
          asmrMetadataService: null,
          service: service,
          snapshotCacheService: library.snapshotCacheService,
          coverArtwork: () => library.coverArtworkCacheService,
          syncState: () {},
          notifyCoverChanged: () {},
        );
        addTearDown(metadata.dispose);
        final paused = Completer<void>();
        final release = Completer<bool>();
        final expectedReads = importing ? 32 : 4;
        Future<bool> waitForIdle() async {
          if (documents.readCount < expectedReads) return true;
          if (!paused.isCompleted) paused.complete();
          return release.future;
        }

        final operation = importing
            ? metadata.importBackups(waitForIdle: waitForIdle)
            : metadata.backfillMissingDurations(waitForIdle: waitForIdle);
        await paused.future.timeout(const Duration(seconds: 2));
        expect(documents.readCount, expectedReads);
        await Future<void>.delayed(Duration.zero);
        expect(documents.readCount, expectedReads);
        release.complete(false);
        await operation;
        expect(documents.readCount, expectedReads);
        if (importing) {
          expect(
            await repository.loadAppSetting('backup_restore_authoritative_v1'),
            isNull,
          );
        }
      },
    );
  }

  test(
    'missing-only detail import skips JSON when database detail exists',
    () async {
      final workDir = await Directory.systemTemp.createTemp(
        'library_detail_import_skip_',
      );
      addTearDown(() async {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      });
      final trackPath = path.join(workDir.path, '01.mp3');
      final target = AudioDetailTarget.libraryRootFolder(workDir.path);
      runtimeGraph.library.addWatchedFolder(workDir.path, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: workDir.path,
            groupTitle: 'Work',
            groupSubtitle: workDir.path,
            isSingle: false,
          ),
        ],
        persist: false,
      );
      await runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(target).copyWith(workTitle: 'Database title'),
      );
      await File(
        path.join(workDir.path, audioDetailDocumentName),
      ).writeAsString('{invalid json');
      runtimeGraph.library.detailCacheService.clear();

      final result = await runtimeGraph.library.importAudioDetailBackups(
        onlyMissing: true,
      );

      expect(result.importedCount, 0);
      expect(result.failureCount, 0);
      expect(
        (await runtimeGraph.library.loadAudioDetail(target)).detail.workTitle,
        'Database title',
      );
    },
  );

  test(
    'missing-only detail import restores an absent database detail',
    () async {
      final workDir = await Directory.systemTemp.createTemp(
        'library_detail_import_missing_',
      );
      addTearDown(() async {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      });
      final trackPath = path.join(workDir.path, '01.mp3');
      final target = AudioDetailTarget.libraryRootFolder(workDir.path);
      runtimeGraph.library.addWatchedFolder(workDir.path, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: workDir.path,
            groupTitle: 'Work',
            groupSubtitle: workDir.path,
            isSingle: false,
          ),
        ],
        persist: false,
      );
      await runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(target).copyWith(workTitle: 'Backup title'),
      );
      await db.delete('audio_details');
      runtimeGraph.library.detailCacheService.clear();

      final result = await runtimeGraph.library.importAudioDetailBackups(
        onlyMissing: true,
      );

      expect(result.importedCount, 1);
      expect(
        (await runtimeGraph.library.loadAudioDetail(target)).detail.workTitle,
        'Backup title',
      );
    },
  );

  test('persisted state reset clears cached audio details', () async {
    final workDir = await Directory.systemTemp.createTemp(
      'library_detail_restore_cache_',
    );
    addTearDown(() async {
      if (await workDir.exists()) await workDir.delete(recursive: true);
    });
    final target = AudioDetailTarget.libraryRootFolder(workDir.path);
    await runtimeGraph.library.saveAudioDetail(
      AudioDetail.empty(target).copyWith(workTitle: 'Before restore'),
    );
    expect(
      (await runtimeGraph.library.loadAudioDetail(target)).detail.workTitle,
      'Before restore',
    );
    await (runtimeGraph.library.databaseRepository as AudioDetailStore).upsert(
      AudioDetail.empty(target).copyWith(
        workTitle: 'Restored database title',
        createdAt: DateTime.utc(2100),
        updatedAt: DateTime.utc(2100),
      ),
    );

    await runtimeGraph.library.resetPersistedState();
    final reloaded = await runtimeGraph.library.loadAudioDetail(target);

    expect(reloaded.detail.workTitle, 'Restored database title');
  });

  test('persisted state reset cancels stale duration detail writes', () async {
    final workDir = await Directory.systemTemp.createTemp(
      'library_detail_restore_race_',
    );
    addTearDown(() async {
      if (await workDir.exists()) await workDir.delete(recursive: true);
    });
    final target = AudioDetailTarget.libraryRootFolder(workDir.path);
    final trackPath = path.join(workDir.path, '01.mp3');
    runtimeGraph.library.addWatchedFolder(workDir.path, notify: false);
    runtimeGraph.library.addTracks(
      List<MusicTrack>.generate(
        backgroundProbeConcurrency + 3,
        (index) => MusicTrack(
          path: path.join(workDir.path, '0${index + 1}.mp3'),
          displayName: '0${index + 1}',
          groupKey: workDir.path,
          groupTitle: 'Work',
          groupSubtitle: workDir.path,
          isSingle: false,
        ),
      ),
      persist: false,
    );
    await runtimeGraph.library.saveAudioDetail(
      AudioDetail.empty(target).copyWith(workTitle: 'Before restore'),
    );
    final durationReadStarted = Completer<void>();
    final releaseDurationRead = Completer<void>();
    final probedPaths = <String>[];
    final backfill = runtimeGraph.library.backfillMissingLibraryDurations(
      durationReader: (trackPath) async {
        probedPaths.add(trackPath);
        if (probedPaths.length == backgroundProbeConcurrency) {
          durationReadStarted.complete();
        }
        await releaseDurationRead.future;
        return const Duration(minutes: 5);
      },
    );
    await durationReadStarted.future;

    await runtimeGraph.library.resetPersistedState();
    await (runtimeGraph.library.databaseRepository as AudioDetailStore).upsert(
      AudioDetail.empty(target).copyWith(
        workTitle: 'Restored database title',
        createdAt: DateTime.utc(2100),
        updatedAt: DateTime.utc(2100),
      ),
    );
    releaseDurationRead.complete();
    await backfill;

    expect(probedPaths, hasLength(backgroundProbeConcurrency));

    final persisted =
        await (runtimeGraph.library.databaseRepository as AudioDetailStore)
            .load(target);
    expect(persisted?.workTitle, 'Restored database title');
    expect(persisted?.duration, isNull);
    expect(runtimeGraph.library.trackByPath(trackPath), isNull);
    expect(
      (await runtimeGraph.library.databaseRepository.loadAllTracks()).where(
        (track) => track.path == trackPath,
      ),
      isEmpty,
    );
  });

  // 鈹€鈹€ multi-session playback stability 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

  group('library folder restore', () {
    test(
      'scanIdle waits for cancelled scan cleanup and ignores stale completion',
      () async {
        final facade = runtimeGraph.library;
        await facade.scanIdle;
        final generation = facade.tryBeginScan(source: '/music/pending');
        var released = false;
        final idle = facade.scanIdle.then((_) => released = true);

        facade.cancelScan();
        facade.finishScan(generation + 1);
        await Future<void>.delayed(Duration.zero);
        expect(facade.isScanning, isFalse);
        expect(released, isFalse);

        facade.finishScan(generation);
        await idle;
        expect(released, isTrue);
        await facade.scanIdle;
      },
    );

    test('scan generations reject stale progress and stale completion', () {
      final first = runtimeGraph.library.tryBeginScan(source: '/music/first');
      expect(first, greaterThan(0));
      expect(runtimeGraph.library.tryBeginScan(source: '/music/second'), 0);

      runtimeGraph.library.setScanProgress(
        generation: first + 1,
        foundCount: 99,
        stage: FolderScanStage.enumerating,
      );
      expect(runtimeGraph.library.scanFoundCount, 0);

      runtimeGraph.library.cancelScan();
      expect(runtimeGraph.library.tryBeginScan(source: '/music/second'), 0);
      runtimeGraph.library.finishScan(first);
      final second = runtimeGraph.library.tryBeginScan(source: '/music/second');
      expect(second, greaterThan(first));
      runtimeGraph.library.finishScan(first);
      expect(runtimeGraph.library.isScanGenerationActive(second), isTrue);

      runtimeGraph.library.finishScan(second);
      expect(runtimeGraph.library.isScanning, isFalse);
    });

    test(
      'background scan progress does not notify visible library UI',
      () async {
        final facade = runtimeGraph.library;
        var stateCount = 0;
        final subscription = facade.states.listen((_) => stateCount++);
        addTearDown(subscription.cancel);

        final backgroundGeneration = facade.tryBeginScan(
          source: 'background-folder',
          background: true,
        );
        await Future<void>.delayed(Duration.zero);
        final afterBackgroundStart = stateCount;

        facade.setScanProgress(
          generation: backgroundGeneration,
          currentFolder: 'background-folder',
          foundCount: 1,
          duplicateCount: 2,
        );
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(stateCount, afterBackgroundStart);

        facade.finishScan(backgroundGeneration);
        final foregroundGeneration = facade.tryBeginScan(
          source: 'foreground-folder',
        );
        await Future<void>.delayed(Duration.zero);
        final afterForegroundStart = stateCount;

        facade.setScanProgress(
          generation: foregroundGeneration,
          currentFolder: 'foreground-folder',
          foundCount: 3,
        );
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(stateCount, greaterThan(afterForegroundStart));

        facade.finishScan(foregroundGeneration);
      },
    );

    test(
      'background refresh commits changed tracks once after batch',
      () async {
        var notificationCount = 0;
        final subscription = runtimeGraph.library.states.listen((_) {
          notificationCount++;
        });
        addTearDown(subscription.cancel);

        final generation = runtimeGraph.library.tryBeginScan(
          source: 'background-folder',
          background: true,
        );
        await Future<void>.delayed(Duration.zero);
        final afterScanStart = notificationCount;
        await runtimeGraph.library.beginLibraryBatch();
        runtimeGraph.library.addOrReplaceTracks(
          <MusicTrack>[
            MusicTrack(
              path: '/library/work/new.mp3',
              displayName: 'new',
              groupKey: '/library/work',
              groupTitle: 'work',
              groupSubtitle: '/library/work',
              isSingle: false,
            ),
          ],
          persist: false,
        );
        runtimeGraph.library.setScanProgress(
          currentFolder: 'background-folder',
        );
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(notificationCount, afterScanStart);

        await runtimeGraph.library.endLibraryBatch();
        await Future<void>.delayed(Duration.zero);
        runtimeGraph.library.finishScan(generation);

        expect(notificationCount, greaterThan(afterScanStart));
      },
    );

    test(
      'rolled back batch additions do not return after database reload',
      () async {
        await runtimeGraph.runtime.dispose();
        runtimeGraph = createTestRuntimeGraph(
          notificationService: notificationService,
          persistenceRepository: TestPersistenceRepository(
            database: AppDatabase.test(db),
          ),
          skipPersistence: false,
        );
        const root = '/library/cancelled';
        final track = MusicTrack(
          path: '$root/01.mp3',
          displayName: '01',
          groupKey: root,
          groupTitle: 'cancelled',
          groupSubtitle: root,
          isSingle: false,
        );
        await runtimeGraph.library.beginLibraryBatch();
        runtimeGraph.library.recordLibraryEntriesForTracks(root, <MusicTrack>[
          track,
        ]);
        runtimeGraph.library.addOrReplaceTracks(<MusicTrack>[
          track,
        ]);
        runtimeGraph.library.removeTracksByPath(<String>[track.path]);
        runtimeGraph.library.removeLibraryEntriesByPaths(root, <String>[
          track.path,
        ]);
        await runtimeGraph.library.endLibraryBatch();

        expect(runtimeGraph.library.library, isEmpty);
        expect(
          await runtimeGraph.library.databaseRepository.loadAllTracks(),
          isEmpty,
        );
        expect(
          await runtimeGraph.library.databaseRepository.loadLibraryEntries(
            root,
          ),
          isEmpty,
        );
      },
    );

    test('library entry persistence is deferred until batch close', () async {
      await runtimeGraph.runtime.dispose();
      final countingRepository = _CountingTestPersistenceRepository(
        AppDatabase.test(db),
      );
      runtimeGraph = createTestRuntimeGraph(
        notificationService: notificationService,
        persistenceRepository: countingRepository,
        skipPersistence: false,
      );

      const libraryPath = '/library/root';
      const trackPath = '/library/root/work/01.mp3';
      final firstTrack = MusicTrack(
        path: trackPath,
        displayName: '01',
        groupKey: '/library/root/work',
        groupTitle: 'work',
        groupSubtitle: '/library/root/work',
        isSingle: false,
        scannedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      final renamedTrack = MusicTrack(
        path: trackPath,
        displayName: '01 renamed',
        groupKey: '/library/root/work',
        groupTitle: 'work',
        groupSubtitle: '/library/root/work',
        isSingle: false,
        scannedAt: DateTime.fromMillisecondsSinceEpoch(2000),
      );

      await runtimeGraph.library.beginLibraryBatch();
      runtimeGraph.library.recordLibraryEntriesForTracks(
        libraryPath,
        <MusicTrack>[firstTrack],
      );
      runtimeGraph.library.recordLibraryEntriesForTracks(
        libraryPath,
        <MusicTrack>[renamedTrack],
      );

      expect(
        runtimeGraph.library.libraryEntriesForLibrary(libraryPath),
        isNotEmpty,
      );
      expect(countingRepository.upsertLibraryEntriesCallCount, 0);
      expect(await db.query('library_entries'), isEmpty);

      await runtimeGraph.library.endLibraryBatch();

      expect(countingRepository.upsertLibraryEntriesCallCount, 1);
      final rows = await db.query(
        'library_entries',
        where: 'kind = ?',
        whereArgs: [LibraryEntryKind.track.dbValue],
      );
      expect(rows, hasLength(1));
      expect(rows.single['display_name'], '01 renamed');
    });

    for (final sourceRoot in ['/music', 'C:/music']) {
      test(
        'cancelled library promotion preserves persisted track classification ($sourceRoot)',
        () async {
          await runtimeGraph.runtime.dispose();
          runtimeGraph = createTestRuntimeGraph(
            notificationService: notificationService,
            persistenceRepository: TestPersistenceRepository(
              database: AppDatabase.test(db),
            ),
            skipPersistence: false,
          );
          final root = PathMatcher.normalize(sourceRoot);
          final trackPath = PathMatcher.normalize('$sourceRoot/existing.mp3');
          final original = MusicTrack(
            path: trackPath,
            displayName: 'Original track',
            groupKey: root,
            groupTitle: 'Original folder',
            groupSubtitle: root,
            isSingle: false,
            isFavorite: true,
            tags: const <String>['keep'],
          );
          await runtimeGraph.library.beginLibraryBatch();
          runtimeGraph.library.addWatchedFolder(root, notify: false);
          runtimeGraph.library.addOrReplaceTracks(<MusicTrack>[
            original,
          ]);
          await runtimeGraph.library.endLibraryBatch();

          final dataSource = _JsonPreservationScanDataSource()
            ..configure(
              selectedPath: root,
              tracks: <ScannedTrack>[_scannedTrackForPath(trackPath)],
              afterChunk: () {
                expect(
                  runtimeGraph.library.trackByPath(trackPath)?.isSingle,
                  isTrue,
                );
                runtimeGraph.library.cancelScan();
              },
            );
          final outcome = await LibraryScannerService(dataSource: dataSource)
              .addLibrary(
                provider: runtimeGraph.library,
                labels: const LibraryScanLabels(
                  chooseMusicFolder: 'folder',
                  chooseLibraryFolder: 'library',
                  chooseAudioFiles: 'files',
                  importedFiles: 'imported',
                  manuallySelectedFiles: 'selected',
                ),
              );

          expect(outcome?.code, LibraryScanOutcomeCode.cancelled);
          expect(
            runtimeGraph.library.trackByPath(trackPath)?.isSingle,
            isFalse,
          );
          expect(runtimeGraph.library.watchedLibraries, isEmpty);
          await runtimeGraph.runtime.dispose();
          runtimeGraph = createTestRuntimeGraph(
            notificationService: notificationService,
            persistenceRepository: TestPersistenceRepository(
              database: AppDatabase.test(db),
            ),
            skipPersistence: false,
          );
          await runtimeGraph.library.loadPersistedState();
          final restored = runtimeGraph.library.trackByPath(trackPath)!;
          expect(runtimeGraph.library.library, hasLength(1));
          expect(restored.isSingle, isFalse);
          expect(restored.groupKey, root);
          expect(restored.groupTitle, 'Original folder');
          expect(restored.displayName, 'Original track');
          expect(restored.isFavorite, isTrue);
          final detail = await runtimeGraph.library.databaseRepository
              .loadTrackDetail(trackPath);
          expect(detail?.tags, const <String>['keep']);
          expect(
            runtimeGraph.library.audioDetailTargetForTrack(restored),
            AudioDetailTarget.libraryRootFolder(root),
          );
        },
      );
    }

    test(
      'unchanged watched folder refresh keeps library revision stable',
      () async {
        final folder = await Directory.systemTemp.createTemp(
          'library_noop_refresh_',
        );
        addTearDown(() async {
          if (await folder.exists()) {
            await folder.delete(recursive: true);
          }
        });

        final trackPath = '${folder.path}${Platform.pathSeparator}01.mp3';
        await File(trackPath).writeAsBytes(const <int>[1, 2, 3]);

        final normalizedFolderPath = path.normalize(folder.path);
        final track = MusicTrack(
          path: trackPath,
          displayName: '01',
          groupKey: normalizedFolderPath,
          groupTitle: path.basename(normalizedFolderPath),
          groupSubtitle: normalizedFolderPath,
          isSingle: false,
          fileSizeBytes: 3,
          modifiedAt: (await File(trackPath).stat()).modified,
        );
        runtimeGraph.library.addWatchedFolder(
          normalizedFolderPath,
          notify: false,
        );
        runtimeGraph.library.addTracks(
          <MusicTrack>[track],
          persist: false,
        );
        runtimeGraph.library.recordLibraryEntriesForTracks(
          normalizedFolderPath,
          <MusicTrack>[track],
          persist: false,
        );
        for (
          var i = 0;
          i < 100 && runtimeGraph.library.libraryTree.isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(runtimeGraph.library.libraryTree, isNotEmpty);

        final beforeRevision = runtimeGraph.library.contentRevision;
        final scanner = LibraryScannerService();
        await scanner.refreshWatchedFolders(
          provider: runtimeGraph.library,
          labels: const LibraryScanLabels(
            chooseMusicFolder: 'Choose music folder',
            chooseLibraryFolder: 'Choose library folder',
            chooseAudioFiles: 'Choose audio files',
            importedFiles: 'Imported Files',
            manuallySelectedFiles: 'Manually Selected Files',
          ),
        );

        final refreshedTrack = runtimeGraph.library.trackByPath(trackPath);
        expect(
          refreshedTrack,
          same(track),
          reason: 'before=${track.toJson()} after=${refreshedTrack?.toJson()}',
        );
        expect(runtimeGraph.library.contentRevision, beforeRevision);
      },
    );

    test('addOrReplaceTracks ignores unchanged rescan metadata', () async {
      final initialModifiedAt = DateTime.fromMillisecondsSinceEpoch(1000);
      final initialScannedAt = DateTime.fromMillisecondsSinceEpoch(2000);
      final refreshedScannedAt = DateTime.fromMillisecondsSinceEpoch(3000);
      const trackPath = '/library/work/01.mp3';

      runtimeGraph.library.addTracks(
        <MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: '/library/work',
            groupTitle: 'work',
            groupSubtitle: '/library/work',
            isSingle: false,
            scannedAt: initialScannedAt,
            fileSizeBytes: 123,
            modifiedAt: initialModifiedAt,
          ),
        ],
        persist: false,
      );

      final beforeRefresh = runtimeGraph.library.library.single;
      var notificationCount = 0;
      final subscription = runtimeGraph.library.states
          .map((state) => state.contentRevision)
          .distinct()
          .skip(1)
          .listen((_) {
            notificationCount++;
          });
      addTearDown(subscription.cancel);

      runtimeGraph.library.addOrReplaceTracks(<MusicTrack>[
        MusicTrack(
          path: trackPath,
          displayName: '01',
          groupKey: '/library/work',
          groupTitle: 'work',
          groupSubtitle: '/library/work',
          isSingle: false,
          scannedAt: refreshedScannedAt,
          fileSizeBytes: 123,
          modifiedAt: initialModifiedAt,
        ),
      ], persist: false);
      await Future<void>.delayed(Duration.zero);

      expect(notificationCount, 0);
      expect(runtimeGraph.library.library.single, same(beforeRefresh));

      runtimeGraph.library.addOrReplaceTracks(<MusicTrack>[
        MusicTrack(
          path: trackPath,
          displayName: '01 renamed',
          groupKey: '/library/work',
          groupTitle: 'work',
          groupSubtitle: '/library/work',
          isSingle: false,
          scannedAt: refreshedScannedAt,
          fileSizeBytes: 123,
          modifiedAt: initialModifiedAt,
        ),
      ], persist: false);
      await Future<void>.delayed(Duration.zero);

      expect(notificationCount, 1);
      expect(runtimeGraph.library.library.single.displayName, '01 renamed');
    });

    test('folder rescan prunes tracks and entries deleted from disk', () async {
      final libraryRoot = await Directory.systemTemp.createTemp(
        'library_prune_',
      );
      addTearDown(() async {
        if (await libraryRoot.exists()) {
          await libraryRoot.delete(recursive: true);
        }
      });

      final keptPath = '${libraryRoot.path}${Platform.pathSeparator}kept.mp3';
      final keptFolderPath =
          '${libraryRoot.path}${Platform.pathSeparator}kept_folder';
      final deletedFolderPath =
          '${libraryRoot.path}${Platform.pathSeparator}deleted_folder';
      final deletedPath =
          '$deletedFolderPath${Platform.pathSeparator}deleted.mp3';

      runtimeGraph.library.addWatchedLibrary(libraryRoot.path, notify: false);
      runtimeGraph.library.recordLibraryEntriesForTracks(
        libraryRoot.path,
        const <MusicTrack>[],
        folderPaths: <String>[keptFolderPath, deletedFolderPath],
        persist: false,
      );
      runtimeGraph.library.addTracks(<MusicTrack>[
        MusicTrack(
          path: keptPath,
          displayName: 'kept',
          groupKey: libraryRoot.path,
          groupTitle: 'library',
          groupSubtitle: libraryRoot.path,
          isSingle: false,
        ),
        MusicTrack(
          path: deletedPath,
          displayName: 'deleted',
          groupKey: libraryRoot.path,
          groupTitle: 'library',
          groupSubtitle: libraryRoot.path,
          isSingle: false,
        ),
      ]);

      runtimeGraph.library.removeTracksDeletedFromFolder(libraryRoot.path, {
        keptPath,
      });
      runtimeGraph.library.removeLibraryEntriesDeletedFromFolder(
        libraryRoot.path,
        libraryRoot.path,
        {keptPath, keptFolderPath},
      );

      expect(runtimeGraph.library.trackByPath(keptPath), isNotNull);
      expect(runtimeGraph.library.trackByPath(deletedPath), isNull);
      expect(
        runtimeGraph.library
            .libraryEntriesForLibrary(libraryRoot.path)
            .where((entry) => entry.path == deletedPath),
        isEmpty,
      );
      expect(
        runtimeGraph.library
            .libraryEntriesForLibrary(libraryRoot.path)
            .where((entry) => entry.path == deletedFolderPath),
        isEmpty,
      );
      expect(
        runtimeGraph.library
            .libraryEntriesForLibrary(libraryRoot.path)
            .where((entry) => entry.path == keptFolderPath),
        hasLength(1),
      );
    });

    test(
      'content folder exclusion stores the canonical library child path',
      () async {
        const libraryRoot =
            'content://com.android.externalstorage.documents/tree/primary%3AASMR';
        const childFolder = '$libraryRoot/document/primary%3AASMR%2FWorkA';
        const syntheticChildFolder = '$libraryRoot::WorkA';
        const trackPath =
            'content://com.android.externalstorage.documents/tree/primary%3AASMR/document/primary%3AASMR%2FWorkA%2F01.mp3';

        runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
        runtimeGraph.library.addWatchedFolder(childFolder, notify: false);
        runtimeGraph.library.addTracks(<MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: syntheticChildFolder,
            groupTitle: 'WorkA',
            groupSubtitle: syntheticChildFolder,
            isSingle: false,
          ),
        ]);

        final result = await runtimeGraph.library.removeFolder(childFolder);

        expect(result, LibraryRemovalKind.libraryFolderRecoverable);
        expect(
          runtimeGraph.library.excludedFoldersForLibrary(libraryRoot),
          <String>[syntheticChildFolder],
        );
        expect(
          runtimeGraph.library
              .libraryEntriesForLibrary(libraryRoot)
              .where((entry) => entry.path == syntheticChildFolder),
          hasLength(1),
        );
        expect(
          runtimeGraph.library
              .libraryEntriesForLibrary(libraryRoot)
              .where((entry) => entry.path == syntheticChildFolder)
              .single
              .isExcluded,
          isTrue,
        );
      },
    );

    group('unified removal routing', () {
      MusicTrack track({
        required String path,
        required String groupKey,
        bool isSingle = false,
      }) {
        return MusicTrack(
          path: path,
          displayName: '01',
          groupKey: groupKey,
          groupTitle: 'work',
          groupSubtitle: groupKey,
          isSingle: isSingle,
        );
      }

      test('permanently removes a standalone audio file', () async {
        final audio = track(
          path: '/single/01.mp3',
          groupKey: '__single_files__',
          isSingle: true,
        );
        runtimeGraph.library.addTracks(
          <MusicTrack>[audio],
          persist: false,
        );

        final result = await runtimeGraph.library.removeTrack(audio.path);

        expect(result, LibraryRemovalKind.standaloneAudioPermanent);
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);
        expect(
          runtimeGraph.library.excludedTracksForLibrary('/single'),
          isEmpty,
        );
      });

      test('permanently removes a standalone folder source', () async {
        const folderPath = '/standalone/work';
        const unrelatedFolder = '/other/work';
        final audio = track(path: '$folderPath/01.mp3', groupKey: folderPath);
        runtimeGraph.library
          ..addWatchedFolder(folderPath, notify: false)
          ..addTracks(<MusicTrack>[audio], persist: false);
        final covers = runtimeGraph.library.coverArtworkCacheService;
        final removedRevision = covers.revisionForScope(folderPath);
        final unrelatedRevision = covers.revisionForScope(unrelatedFolder);

        final result = await runtimeGraph.library.removeFolder(folderPath);

        expect(result, LibraryRemovalKind.standaloneFolderPermanent);
        expect(runtimeGraph.library.watchedFolders, isEmpty);
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);
        expect(covers.revisionForScope(folderPath), isNot(removedRevision));
        expect(covers.revisionForScope(unrelatedFolder), unrelatedRevision);
      });

      test('keeps standalone folder audio removed until reimport', () async {
        const folderPath = '/standalone/work';
        final audio = track(path: '$folderPath/01.mp3', groupKey: folderPath);
        runtimeGraph.library
          ..addWatchedFolder(folderPath, notify: false)
          ..addTracks(<MusicTrack>[audio], persist: false);

        final result = await runtimeGraph.library.removeTrack(audio.path);
        await pumpEventQueue();

        expect(result, LibraryRemovalKind.folderAudioPermanent);
        expect(
          runtimeGraph.library.excludedTracksForLibrary(folderPath),
          <String>[path.normalize(audio.path)],
        );
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);

        await runtimeGraph.library.clearLibraryExclusions(folderPath);
        await pumpEventQueue();
        expect(runtimeGraph.library.trackByPath(audio.path), isNotNull);
      });

      test('permanently removes a library root', () async {
        const libraryPath = '/library';
        const folderPath = '$libraryPath/work';
        final audio = track(path: '$folderPath/01.mp3', groupKey: folderPath);
        runtimeGraph.library
          ..addWatchedLibrary(libraryPath, notify: false)
          ..addWatchedFolder(folderPath, notify: false)
          ..addTracks(<MusicTrack>[audio], persist: false);

        final result = await runtimeGraph.library.removeFolder(libraryPath);

        expect(result, LibraryRemovalKind.libraryPermanent);
        expect(runtimeGraph.library.watchedLibraries, isEmpty);
        expect(runtimeGraph.library.watchedFolders, isEmpty);
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);
      });

      test('excludes and restores a library child folder', () async {
        const libraryPath = '/library';
        const folderPath = '$libraryPath/work';
        final audio = track(path: '$folderPath/01.mp3', groupKey: folderPath);
        runtimeGraph.library
          ..addWatchedLibrary(libraryPath, notify: false)
          ..addWatchedFolder(folderPath, notify: false)
          ..recordLibraryEntriesForTracks(
            libraryPath,
            <MusicTrack>[audio],
            folderPaths: const <String>[folderPath],
            persist: false,
          )
          ..addTracks(<MusicTrack>[audio], persist: false);

        final result = await runtimeGraph.library.removeFolder(folderPath);
        await pumpEventQueue();

        expect(result, LibraryRemovalKind.libraryFolderRecoverable);
        expect(
          runtimeGraph.library.excludedFoldersForLibrary(libraryPath),
          <String>[path.normalize(folderPath)],
        );
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);

        runtimeGraph.library.setLibraryFolderExcluded(
          libraryPath,
          folderPath,
          false,
        );
        await pumpEventQueue();
        expect(runtimeGraph.library.trackByPath(audio.path), isNotNull);
      });

      test('excludes and restores a library audio item', () async {
        const libraryPath = '/library';
        const folderPath = '$libraryPath/work';
        final audio = track(path: '$folderPath/01.mp3', groupKey: folderPath);
        runtimeGraph.library
          ..addWatchedLibrary(libraryPath, notify: false)
          ..recordLibraryEntriesForTracks(
            libraryPath,
            <MusicTrack>[audio],
            folderPaths: const <String>[folderPath],
            persist: false,
          )
          ..addTracks(<MusicTrack>[audio], persist: false);

        final result = await runtimeGraph.library.removeTrack(audio.path);
        await pumpEventQueue();

        expect(result, LibraryRemovalKind.libraryAudioRecoverable);
        expect(
          runtimeGraph.library.excludedTracksForLibrary(libraryPath),
          <String>[path.normalize(audio.path)],
        );
        expect(runtimeGraph.library.trackByPath(audio.path), isNull);

        runtimeGraph.library.setLibraryTrackExcluded(
          libraryPath,
          audio.path,
          false,
        );
        await pumpEventQueue();
        expect(runtimeGraph.library.trackByPath(audio.path), isNotNull);
      });
    });

    test('legacy removed folders migrate to recoverable exclusions', () async {
      const libraryPath = '/legacy-library';
      const folderPath = '$libraryPath/work';
      addTearDown(() async {
        await AppPreferences.remove('removed_library_folders_v1');
        await AppPreferences.remove('library_exclusions_v1');
        await AppPreferences.remove('watched_libraries_v1');
      });
      await AppPreferences.setString(
        'watched_libraries_v1',
        json.encode(<String>[libraryPath]),
      );
      await AppPreferences.setString(
        'removed_library_folders_v1',
        json.encode(<String, List<String>>{
          libraryPath: <String>[folderPath],
        }),
      );

      await runtimeGraph.library.loadPersistedState();

      expect(
        runtimeGraph.library.excludedFoldersForLibrary(libraryPath),
        <String>[path.normalize(folderPath)],
      );
      expect(
        await AppPreferences.getString('removed_library_folders_v1'),
        isNull,
      );
      final exclusions =
          json.decode(
                (await AppPreferences.getString('library_exclusions_v1'))!,
              )
              as Map<String, dynamic>;
      expect(
        ((exclusions['folders'] as Map<String, dynamic>)[path.normalize(
                  libraryPath,
                )]
                as List)
            .cast<String>(),
        <String>[path.normalize(folderPath)],
      );
    });

    test('track removal waits for its persistent cleanup', () async {
      await runtimeGraph.runtime.dispose();
      final repository = _BlockingDeletionTestPersistenceRepository(
        AppDatabase.test(db),
      );
      addTearDown(repository.releaseAndWait);
      runtimeGraph = createTestRuntimeGraph(
        notificationService: notificationService,
        persistenceRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
        skipPersistence: false,
      );

      final track = MusicTrack(
        path: '/library/work/01.mp3',
        displayName: '01',
        groupKey: '/library/work',
        groupTitle: 'work',
        groupSubtitle: '/library/work',
        isSingle: false,
      );
      runtimeGraph.library.addTracks(
        <MusicTrack>[track],
        persist: false,
      );
      await repository.upsertTracks(<MusicTrack>[track]);

      final removal = runtimeGraph.library.removeTrack(track.path);
      var completed = false;
      unawaited(removal.then((_) => completed = true));
      await repository.trackDeletionStarted;
      await Future<void>.delayed(Duration.zero);

      expect(runtimeGraph.library.trackByPath(track.path), isNull);
      expect(completed, isFalse);

      repository.releaseTrackDeletion();
      await removal;

      expect(await db.query('tracks'), isEmpty);
      expect(
        json.decode((await repository.loadAppSetting('group_order_v1'))!),
        <Object?>[],
      );
    });

    test('folder removal waits for all persistent cleanup', () async {
      await runtimeGraph.runtime.dispose();
      final repository = _BlockingDeletionTestPersistenceRepository(
        AppDatabase.test(db),
      );
      addTearDown(repository.releaseAndWait);
      runtimeGraph = createTestRuntimeGraph(
        notificationService: notificationService,
        persistenceRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
        skipPersistence: false,
      );

      const folderPath = '/library/work';
      final track = MusicTrack(
        path: '$folderPath/01.mp3',
        displayName: '01',
        groupKey: folderPath,
        groupTitle: 'work',
        groupSubtitle: folderPath,
        isSingle: false,
      );
      final detailTarget = AudioDetailTarget.libraryRootFolder(folderPath);
      runtimeGraph.library
        ..addWatchedFolder(folderPath, notify: false)
        ..recordLibraryEntriesForTracks(folderPath, <MusicTrack>[
          track,
        ], persist: false)
        ..addTracks(<MusicTrack>[track], persist: false);
      await repository.upsertTracks(<MusicTrack>[track]);
      await repository.upsertLibraryEntries(
        runtimeGraph.library.libraryEntriesForLibrary(folderPath),
      );
      await runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(detailTarget),
      );

      final removal = runtimeGraph.library.removeFolder(folderPath);
      var completed = false;
      unawaited(removal.then((_) => completed = true));
      await repository.trackDeletionStarted;
      await repository.libraryEntryDeletionCompleted;
      await Future<void>.delayed(Duration.zero);

      expect(runtimeGraph.library.trackByPath(track.path), isNull);
      expect(runtimeGraph.library.watchedFolders, isEmpty);
      expect(completed, isFalse);

      repository.releaseTrackDeletion();
      await removal;

      expect(await db.query('tracks'), isEmpty);
      expect(await db.query('library_entries'), isEmpty);
      expect(await db.query('audio_details'), isEmpty);
      expect(
        json.decode((await repository.loadAppSetting('watched_folders_v1'))!),
        <Object?>[],
      );
    });

    test('library removal waits for its whole persistent cleanup', () async {
      await runtimeGraph.runtime.dispose();
      final repository = _BlockingDeletionTestPersistenceRepository(
        AppDatabase.test(db),
      );
      addTearDown(repository.releaseAndWait);
      runtimeGraph = createTestRuntimeGraph(
        notificationService: notificationService,
        persistenceRepository: repository,
        jsonDocumentStore: TestJsonDocumentStore(),
        skipPersistence: false,
      );

      const libraryPath = '/library';
      const workPath = '$libraryPath/work';
      const excludedPath = '$libraryPath/excluded';
      final track = MusicTrack(
        path: '$workPath/01.mp3',
        displayName: '01',
        groupKey: workPath,
        groupTitle: 'work',
        groupSubtitle: workPath,
        isSingle: false,
      );
      final rootDetail = AudioDetailTarget.libraryRootFolder(libraryPath);
      final workDetail = AudioDetailTarget.libraryRootFolder(workPath);
      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..addWatchedFolder(workPath, notify: false)
        ..setLibraryFolderExcluded(libraryPath, excludedPath, true)
        ..recordLibraryEntriesForTracks(
          libraryPath,
          <MusicTrack>[track],
          folderPaths: const <String>[workPath],
          persist: false,
        )
        ..addTracks(<MusicTrack>[track], persist: false);
      await repository.upsertTracks(<MusicTrack>[track]);
      await repository.upsertLibraryEntries(
        runtimeGraph.library.libraryEntriesForLibrary(libraryPath),
      );
      await runtimeGraph.library.saveAudioDetail(AudioDetail.empty(rootDetail));
      await runtimeGraph.library.saveAudioDetail(AudioDetail.empty(workDetail));

      final removal = runtimeGraph.library.removeFolder(libraryPath);
      var completed = false;
      unawaited(removal.then((_) => completed = true));
      await repository.trackDeletionStarted;
      await Future<void>.delayed(Duration.zero);

      expect(runtimeGraph.library.watchedLibraries, isEmpty);
      expect(runtimeGraph.library.watchedFolders, isEmpty);
      expect(runtimeGraph.library.trackByPath(track.path), isNull);
      expect(
        runtimeGraph.library.libraryEntriesForLibrary(libraryPath),
        isEmpty,
      );
      expect(completed, isFalse);

      repository.releaseTrackDeletion();
      await removal;

      expect(await db.query('tracks'), isEmpty);
      expect(await db.query('library_entries'), isEmpty);
      expect(await db.query('audio_details'), isEmpty);
      expect(
        json.decode((await repository.loadAppSetting('watched_folders_v1'))!),
        <Object?>[],
      );
      expect(
        json.decode((await repository.loadAppSetting('watched_libraries_v1'))!),
        <Object?>[],
      );
      expect(
        json.decode((await AppPreferences.getString('library_exclusions_v1'))!)
            as Map<String, Object?>,
        <String, Object?>{
          'folders': <String, Object?>{},
          'tracks': <String, Object?>{},
        },
      );
    });

    test('same work uses a first-level folder inside the audio library', () {
      const libraryRoot = 'C:\\Audio\\Library';
      const workRoot = '$libraryRoot\\Work A';
      const firstFolder = '$workRoot\\Disc 1';
      const secondFolder = '$workRoot\\Disc 2';
      const outsideFolder = '$libraryRoot\\Work B';
      const firstPath = '$firstFolder\\01.mp3';
      const secondPath = '$secondFolder\\02.mp3';
      const outsidePath = '$outsideFolder\\03.mp3';

      runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
      runtimeGraph.library.addTracks(<MusicTrack>[
        MusicTrack(
          path: firstPath,
          displayName: '01',
          groupKey: firstFolder,
          groupTitle: 'Disc 1',
          groupSubtitle: firstFolder,
          isSingle: false,
        ),
        MusicTrack(
          path: secondPath,
          displayName: '02',
          groupKey: secondFolder,
          groupTitle: 'Disc 2',
          groupSubtitle: secondFolder,
          isSingle: false,
        ),
        MusicTrack(
          path: outsidePath,
          displayName: '03',
          groupKey: outsideFolder,
          groupTitle: 'Other',
          groupSubtitle: outsideFolder,
          isSingle: false,
        ),
      ]);

      final paths = AudioPathCoordinator(
        library: runtimeGraph.library,
        playback: runtimeGraph.playback,
      );

      expect(
        paths.tracksInSameWork(firstPath).map((track) => track.path).toSet(),
        <String>{firstPath, secondPath},
      );
      expect(paths.workRootForTrack(firstPath), workRoot);
      expect(paths.rootFolderName(firstPath), 'Work A');
    });

    test('cross-folder loop stays inside the current work root', () async {
      const libraryRoot = 'C:\\Audio\\Library';
      const workRoot = '$libraryRoot\\Work A';
      const firstPath = '$workRoot\\Disc 1\\01.mp3';
      const secondPath = '$workRoot\\Disc 2\\02.mp3';
      const outsidePath = '$libraryRoot\\Work B\\03.mp3';
      final preparedQueues = <List<String>>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) {
              final arguments = Map<String, Object?>.from(
                call.arguments as Map<Object?, Object?>,
              );
              final queue = (arguments['queue'] as List<dynamic>? ?? const [])
                  .whereType<Map<Object?, Object?>>()
                  .map((item) => item['path'] as String)
                  .toList(growable: false);
              preparedQueues.add(queue);
            }
            return <String, Object?>{'ok': true, 'value': null};
          });

      runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
      runtimeGraph.library.addTracks(<MusicTrack>[
        MusicTrack(
          path: firstPath,
          displayName: '01',
          groupKey: '$workRoot\\Disc 1',
          groupTitle: 'Disc 1',
          groupSubtitle: '$workRoot\\Disc 1',
          isSingle: false,
        ),
        MusicTrack(
          path: secondPath,
          displayName: '02',
          groupKey: '$workRoot\\Disc 2',
          groupTitle: 'Disc 2',
          groupSubtitle: '$workRoot\\Disc 2',
          isSingle: false,
        ),
        MusicTrack(
          path: outsidePath,
          displayName: '03',
          groupKey: '$libraryRoot\\Work B',
          groupTitle: 'Work B',
          groupSubtitle: '$libraryRoot\\Work B',
          isSingle: false,
        ),
      ]);

      await runtimeGraph.playback.spawnSession(
        runtimeGraph.library.trackByPath(secondPath)!,
        autoPlay: false,
      );
      final session = runtimeGraph.playback.activeSessions.single;
      for (var i = 0; i < 50 && session.isLoading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await runtimeGraph.playback.setSessionLoopMode(
        session.id,
        SessionLoopMode.crossSequential,
      );
      await runtimeGraph.playback.seekSessionToNext(session.id);

      expect(session.currentTrackPath, firstPath);
      expect(preparedQueues, isEmpty);
      final queue = await runtimeGraph.playbackCommands.nativePlaybackQueueFor(
        session,
        currentPath: session.currentTrackPath,
      );
      expect(queue.map((item) => item['path']).toSet(), <String>{
        firstPath,
        secondPath,
      });
      await runtimeGraph.playback.toggleSessionPlayPause(session.id);
      await runtimeGraph.playback.pendingSessionPreparation;
      expect(preparedQueues, isNotEmpty);
      expect(preparedQueues.last.toSet(), <String>{firstPath, secondPath});
    });

    test(
      'folder exclusion keeps entry tree and restores tracks from it',
      () async {
        final libraryRoot = await Directory.systemTemp.createTemp(
          'library_entries_',
        );
        addTearDown(() async {
          if (await libraryRoot.exists()) {
            await libraryRoot.delete(recursive: true);
          }
        });
        final folder = '${libraryRoot.path}${Platform.pathSeparator}work';
        final trackPath = '$folder${Platform.pathSeparator}01.mp3';

        runtimeGraph.library.addWatchedLibrary(libraryRoot.path, notify: false);
        runtimeGraph.library.addTracks(<MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: folder,
            groupTitle: 'work',
            groupSubtitle: folder,
            isSingle: false,
          ),
        ]);

        runtimeGraph.library.setLibraryFolderExcluded(
          libraryRoot.path,
          folder,
          true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(runtimeGraph.library.trackByPath(trackPath), isNull);
        expect(
          runtimeGraph.library
              .libraryEntriesForLibrary(libraryRoot.path)
              .where((entry) => entry.path == folder || entry.path == trackPath)
              .every((entry) => entry.isExcluded),
          isTrue,
        );

        runtimeGraph.library.setLibraryFolderExcluded(
          libraryRoot.path,
          folder,
          false,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(runtimeGraph.library.trackByPath(trackPath), isNotNull);
        expect(
          runtimeGraph.library
              .libraryEntriesForLibrary(libraryRoot.path)
              .where((entry) => entry.path == folder || entry.path == trackPath)
              .every((entry) => entry.isActive),
          isTrue,
        );
      },
    );

    test('restoring an excluded content folder repopulates its tracks', () async {
      const libraryRoot = 'content://provider/tree/root';
      const restoredFolder = '$libraryRoot::WorkA';
      const trackPath = '$libraryRoot/document/123';
      final library = LibraryFacade.create(
        databaseRepository: runtimeGraph.library.databaseRepository,
        entryEditorService: LibraryEntryEditorService(
          fileCacheGateway: _RestorableDocumentGateway(
            NativeScanResult.success(
              [
                const ScannedTrack(
                  path: trackPath,
                  displayName: '01',
                  groupKey: restoredFolder,
                  groupTitle: 'WorkA',
                  groupSubtitle: 'WorkA',
                  isSingle: false,
                  isVideo: true,
                ),
              ],
              {trackPath},
              completenessKnown: true,
            ),
          ),
          isAndroid: () => true,
        ),
      );
      addTearDown(library.dispose);
      library.addWatchedLibrary(libraryRoot, notify: false);
      library.setLibraryFolderExcluded(libraryRoot, restoredFolder, true);
      library.setLibraryFolderExcluded(libraryRoot, restoredFolder, false);
      await pumpEventQueue();

      final restoredTrack = library.trackByPath(trackPath);
      expect(restoredTrack, isNotNull);
      expect(restoredTrack!.groupKey, restoredFolder);
      expect(restoredTrack.displayName, '01');
      expect(restoredTrack.isVideo, isTrue);
    });

    test('standalone imported folder exclusions survive refresh semantics '
        'until cleared', () async {
      final folder = await Directory.systemTemp.createTemp(
        'standalone_folder_exclusion_',
      );
      addTearDown(() async {
        if (await folder.exists()) {
          await folder.delete(recursive: true);
        }
      });

      final trackPath = '${folder.path}${Platform.pathSeparator}01.mp3';
      await File(trackPath).writeAsBytes(const <int>[1, 2, 3]);

      runtimeGraph.library.addWatchedFolder(folder.path, notify: false);
      runtimeGraph.library.addTracks(<MusicTrack>[
        MusicTrack(
          path: trackPath,
          displayName: '01',
          groupKey: folder.path,
          groupTitle: 'standalone',
          groupSubtitle: folder.path,
          isSingle: false,
        ),
      ]);

      runtimeGraph.library.setLibraryTrackExcluded(
        folder.path,
        trackPath,
        true,
      );

      expect(runtimeGraph.library.hasLibraryExclusions(folder.path), isTrue);
      expect(
        runtimeGraph.library.isLibraryPathExcluded(folder.path, trackPath),
        isTrue,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runtimeGraph.library.trackByPath(trackPath), isNull);

      if (!runtimeGraph.library.isLibraryPathExcluded(folder.path, trackPath)) {
        runtimeGraph.library.addOrReplaceTracks(<MusicTrack>[
          MusicTrack(
            path: trackPath,
            displayName: '01',
            groupKey: folder.path,
            groupTitle: 'standalone',
            groupSubtitle: folder.path,
            isSingle: false,
          ),
        ]);
      }

      expect(runtimeGraph.library.trackByPath(trackPath), isNull);

      await runtimeGraph.library.clearLibraryExclusions(folder.path);

      expect(runtimeGraph.library.trackByPath(trackPath), isNotNull);
      expect(runtimeGraph.library.hasLibraryExclusions(folder.path), isFalse);
    });
  });
}

Future<void> _waitForLibrarySetting(
  LibraryPersistenceRepository repository,
  String key,
  String value,
) async {
  for (var attempt = 0; attempt < 80; attempt++) {
    if (await repository.loadAppSetting(key) == value) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('Startup maintenance did not save $key=$value.');
}

ScannedTrack _scannedTrackForPath(String trackPath) {
  final folder = PathMatcher.parentPath(trackPath)!;
  return ScannedTrack(
    path: trackPath,
    groupKey: folder,
    groupTitle: path.basename(folder),
    groupSubtitle: folder,
    isSingle: false,
    isVideo: false,
  );
}

class _JsonPreservationScanDataSource implements LibraryScanDataSource {
  String _selectedPath = '';
  List<String> _childFolders = const <String>[];
  List<ScannedTrack> _tracks = const <ScannedTrack>[];
  FutureOr<void> Function()? _afterChunk;
  Future<void> Function()? _beforeChunk;

  void configure({
    required String selectedPath,
    List<String> childFolders = const <String>[],
    required List<ScannedTrack> tracks,
    FutureOr<void> Function()? afterChunk,
    Future<void> Function()? beforeChunk,
  }) {
    _selectedPath = selectedPath;
    _childFolders = childFolders;
    _tracks = tracks;
    _afterChunk = afterChunk;
    _beforeChunk = beforeChunk;
  }

  @override
  Future<bool> ensureReadPermissionForSources(Iterable<String> sources) async =>
      true;

  @override
  Future<LibraryChildFolderListing> listImmediateChildFolders(
    String folderPath,
  ) async => (folders: _childFolders, complete: true);

  @override
  Future<String?> pickAudioFolder({required String dialogTitle}) async =>
      _selectedPath;

  @override
  Future<List<PickedAudioFile>?> pickAudioFiles({
    required String dialogTitle,
  }) async => const <PickedAudioFile>[];

  @override
  Future<String> resolveRestorablePath(String source) async => source;

  @override
  Future<NativeScanResult> scanFileSystemFolderChunked(
    String folderPath,
    FutureOr<bool> Function(FolderScanChunk chunk) onChunk,
  ) => scanFolderChunked(folderPath, onChunk);

  @override
  Future<NativeScanResult> scanFolder(String folderPath) async =>
      _resultForCurrentTracks();

  @override
  Future<NativeScanResult> scanFolderChunked(
    String folderPath,
    FutureOr<bool> Function(FolderScanChunk chunk) onChunk, {
    FutureOr<void> Function(FolderScanSessionEvent event)? onProgress,
  }) async {
    final paths = _tracks.map((track) => track.path).toSet();
    await _beforeChunk?.call();
    await onChunk(FolderScanChunk(tracks: _tracks, paths: paths));
    final afterChunk = _afterChunk?.call();
    if (afterChunk is Future<void>) await afterChunk;
    return _resultForCurrentTracks();
  }

  @override
  Future<bool> sourceExists(String source) async => true;

  NativeScanResult _resultForCurrentTracks() => NativeScanResult.success(
    _tracks,
    _tracks.map((track) => track.path).toSet(),
    completenessKnown: true,
  );
}

MusicTrack _localDurationTrack(
  String workPath, {
  String filename = 'audio.mp3',
}) => MusicTrack(
  path: path.join(workPath, filename),
  displayName: 'Audio',
  groupKey: workPath,
  groupTitle: path.basename(workPath),
  groupSubtitle: workPath,
  isSingle: false,
);

class _BlockingMigrationRepository extends _CountingTestPersistenceRepository {
  _BlockingMigrationRepository(super.database);

  bool blockOldRead = true;
  final oldTracks = Completer<List<MusicTrack>>();
  final oldCatalogReads = <String, Completer<String?>>{};

  @override
  Future<List<MusicTrack>> loadStartupTracks() =>
      blockOldRead ? oldTracks.future : super.loadStartupTracks();

  @override
  Future<String?> loadAppSetting(String key) {
    if (!blockOldRead) return super.loadAppSetting(key);
    final request = Completer<String?>();
    oldCatalogReads[key] = request;
    return request.future;
  }
}

class _BlockingStartupRepository extends TestPersistenceRepository {
  _BlockingStartupRepository(AppDatabase database) : super(database: database);

  final requests = <Completer<List<MusicTrack>>>[];

  @override
  Future<List<MusicTrack>> loadStartupTracks() {
    final request = Completer<List<MusicTrack>>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<String?> loadAppSetting(String key) async => '[]';
}

class _BlockingDurationRepository extends TestPersistenceRepository {
  _BlockingDurationRepository(AppDatabase database) : super(database: database);
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> updateTrackDurations(Map<String, Duration> durations) async {
    started.complete();
    await release.future;
    await super.updateTrackDurations(durations);
  }
}

class _CountingTestPersistenceRepository extends TestPersistenceRepository {
  _CountingTestPersistenceRepository(AppDatabase database)
    : super(database: database);

  int upsertLibraryEntriesCallCount = 0;
  int catalogCommitCount = 0;
  Map<String, String>? lastCatalogSettings;
  int updateDurationsCallCount = 0;
  final updatedDurationTrackPaths = <String>[];
  String? failingDetailPath;
  int detailLoadCount = 0;
  int detailBatchLoadCount = 0;
  int labelLoadCount = 0;

  @override
  Future<AudioDetail?> load(AudioDetailTarget target) {
    detailLoadCount++;
    return super.load(target);
  }

  @override
  Future<List<AudioDetail>> loadMany(Iterable<AudioDetailTarget> targets) {
    detailBatchLoadCount++;
    return super.loadMany(targets);
  }

  @override
  Future<Map<String, Duration?>> loadDurations(
    Iterable<AudioDetailTarget> targets,
  ) {
    detailBatchLoadCount++;
    return super.loadDurations(targets);
  }

  @override
  Future<List<TimeSegmentLabel>> loadTimeSegmentLabelsForTarget(
    AudioDetailTarget target,
  ) {
    labelLoadCount++;
    return super.loadTimeSegmentLabelsForTarget(target);
  }

  @override
  Future<void> updateTrackDurations(Map<String, Duration> durations) {
    updateDurationsCallCount++;
    updatedDurationTrackPaths.addAll(durations.keys);
    return super.updateTrackDurations(durations);
  }

  @override
  Future<void> upsert(AudioDetail detail) {
    if (detail.target.targetPath == failingDetailPath &&
        detail.duration != null) {
      return Future<void>.error(StateError('detail save failure'));
    }
    return super.upsert(detail);
  }

  @override
  Future<void> upsertLibraryEntries(
    List<LibraryEntry> entries, {
    int? scanGeneration,
  }) {
    upsertLibraryEntriesCallCount++;
    return super.upsertLibraryEntries(entries, scanGeneration: scanGeneration);
  }

  @override
  Future<void> commitLibraryBatch({
    required List<MusicTrack> tracks,
    required List<LibraryEntry> entries,
    required Map<String, String> catalogSettings,
    List<String> removedTrackPaths = const [],
    Map<String, List<String>> removedEntryPaths = const {},
  }) {
    catalogCommitCount++;
    lastCatalogSettings = catalogSettings;
    if (entries.isNotEmpty) upsertLibraryEntriesCallCount++;
    return super.commitLibraryBatch(
      tracks: tracks,
      entries: entries,
      catalogSettings: catalogSettings,
      removedTrackPaths: removedTrackPaths,
      removedEntryPaths: removedEntryPaths,
    );
  }

  @override
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  }) async {}

  @override
  Future<void> deleteSessions(List<String> sessionIds) async {}
}

final class _CountingJsonDocumentStore implements JsonDocumentStore {
  final _delegate = TestJsonDocumentStore();
  int readCount = 0;
  int writeCount = 0;

  @override
  Future<JsonDocumentReadResult> read(JsonDocumentLocation location) {
    readCount++;
    return _delegate.read(location);
  }

  @override
  Future<JsonDocumentWriteResult> write({
    required JsonDocumentLocation location,
    required Uint8List bytes,
    required JsonDocumentWriteMode mode,
    String? expectedRevision,
  }) {
    writeCount++;
    return _delegate.write(
      location: location,
      bytes: bytes,
      mode: mode,
      expectedRevision: expectedRevision,
    );
  }

  @override
  Future<JsonDocumentDeleteResult> delete({
    required JsonDocumentLocation location,
    required String expectedRevision,
  }) =>
      _delegate.delete(location: location, expectedRevision: expectedRevision);
}

class _BlockingDeletionTestPersistenceRepository
    extends TestPersistenceRepository {
  _BlockingDeletionTestPersistenceRepository(AppDatabase database)
    : super(database: database);

  final Completer<void> _trackDeletionStarted = Completer<void>();
  final Completer<void> _releaseTrackDeletion = Completer<void>();
  final Completer<void> _trackDeletionCompleted = Completer<void>();
  final Completer<void> _libraryEntryDeletionCompleted = Completer<void>();

  Future<void> get trackDeletionStarted => _trackDeletionStarted.future;
  Future<void> get libraryEntryDeletionCompleted =>
      _libraryEntryDeletionCompleted.future;

  void releaseTrackDeletion() {
    if (!_releaseTrackDeletion.isCompleted) {
      _releaseTrackDeletion.complete();
    }
  }

  Future<void> releaseAndWait() async {
    releaseTrackDeletion();
    if (_trackDeletionStarted.isCompleted) {
      await _trackDeletionCompleted.future;
    }
  }

  @override
  Future<void> deleteTracks(List<String> paths) async {
    if (!_trackDeletionStarted.isCompleted) {
      _trackDeletionStarted.complete();
    }
    await _releaseTrackDeletion.future;
    try {
      await super.deleteTracks(paths);
    } finally {
      if (!_trackDeletionCompleted.isCompleted) {
        _trackDeletionCompleted.complete();
      }
    }
  }

  @override
  Future<void> deleteLibraryEntriesForLibrary(String libraryPath) async {
    await super.deleteLibraryEntriesForLibrary(libraryPath);
    if (!_libraryEntryDeletionCompleted.isCompleted) {
      _libraryEntryDeletionCompleted.complete();
    }
  }
}

class _BlockingRestoreRepository extends TestPersistenceRepository {
  _BlockingRestoreRepository(AppDatabase database) : super(database: database);
  String? blockedPath;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Map<String, MusicTrack>> loadTrackDetails(
    Iterable<String> paths,
  ) async {
    if (paths.contains(blockedPath)) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return super.loadTrackDetails(paths);
  }
}

class _RestorableDocumentGateway extends Fake implements FileCachePlatformGateway {
  _RestorableDocumentGateway(this.result);
  final NativeScanResult result;
  @override
  Future<NativeScanResult> scanFolder(String folderPath) async => result;
}
