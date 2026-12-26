import '../../support/test_helpers.dart';
import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/app_language.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/dlsite_metadata.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/features/library/application/audio_detail_document_repository.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/dlsite_metadata_batch_session.dart';
import 'package:doujin_audio/features/library/application/dlsite_metadata_service.dart';
import 'package:doujin_audio/features/library/application/library_catalog.dart';
import 'package:doujin_audio/features/library/application/library_entry_editor_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_organizer.dart';
import 'package:doujin_audio/features/library/application/library_scan_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_scan_data_source.dart';
import 'package:doujin_audio/features/library/application/library_scanner_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/library_sorting.dart';
import 'package:doujin_audio/features/library/application/work_text_service.dart';
import 'package:doujin_audio/features/library/domain/audio_detail_store.dart';
import 'package:doujin_audio/features/library/domain/audio_library_category.dart';
import 'package:doujin_audio/features/library/domain/library_entry.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/domain/library_persistence_repository.dart';
import 'package:doujin_audio/features/library/presentation/library_edit_tree_projection.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

const _scanLabels = LibraryScanLabels(
  chooseMusicFolder: 'music',
  chooseLibraryFolder: 'library',
  chooseAudioFiles: 'files',
  importedFiles: 'imported',
  manuallySelectedFiles: 'selected',
);

MusicTrack _track(
  String trackPath, {
  String? groupKey,
  Duration duration = Duration.zero,
}) {
  final resolvedGroup = groupKey ?? PathMatcher.parentPath(trackPath) ?? '';
  return MusicTrack(
    path: trackPath,
    displayName: path.basenameWithoutExtension(trackPath),
    groupKey: resolvedGroup,
    groupTitle: path.basename(resolvedGroup),
    groupSubtitle: resolvedGroup,
    isSingle: false,
    duration: duration,
    scannedAt: DateTime(2026),
  );
}

Future<({Database db, SqliteLibraryRepository repo, LibraryFacade library})>
_createLibraryFixture() async {
  final db = await SqliteDatabase.open(inMemoryDatabasePath);
  await AppDatabase.createSchemaForTest(db);
  final repo = SqliteLibraryRepository(database: AppDatabase.test(db));
  final library = LibraryFacade.create(databaseRepository: repo)
    ..configureCoverArtworkRuntime(
      isActiveCoverKey: (_) => false,
      onActiveCoverChanged: () {},
    );
  return (db: db, repo: repo, library: library);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late SqliteLibraryRepository repo;
  late LibraryFacade library;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final created = await _createLibraryFixture();
    db = created.db;
    repo = created.repo;
    library = created.library;
  });

  tearDown(() async {
    await library.dispose();
    await db.close();
  });

  test(
    '#3 resetPersistedState waits for scanIdle and clears staged refresh batch state',
    () async {
      const folder = 'C:\\Library\\WorkA';
      final original = _track('C:\\Library\\WorkA\\01.mp3', groupKey: folder);
      library.addWatchedFolder(folder);
      library.addTracks([original]);

      final generation = library.tryBeginScan(source: 'refresh');
      expect(generation, isPositive);
      await library.beginStagedLibraryRefresh();
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: folder,
        libraryRoot: folder,
        tracks: [_track('C:\\Library\\WorkA\\02.mp3', groupKey: folder)],
      );

      var resetCompleted = false;
      final resetFuture = library.resetPersistedState().then((_) {
        resetCompleted = true;
      });
      await pumpEventQueue();
      expect(resetCompleted, isFalse);

      await library.finishStagedLibraryRefresh(commit: false);
      library.finishScan(generation);
      await resetFuture;

      expect(resetCompleted, isTrue);
      expect(library.library, isEmpty);
      expect(library.watchedFolders, isEmpty);

      // Subsequent rollback call must be a no-op since batch state was cleared.
      await library.finishStagedLibraryRefresh(commit: false);
      expect(library.library, isEmpty);
    },
  );

  test(
    '#4 refreshWatchedFolders rolls back and skips cleanup when a later folder throws',
    () async {
      const folderA = 'C:\\RefreshErr\\WorkA';
      const folderB = 'C:\\RefreshErr\\WorkB';
      final staleInA = _track(
        'C:\\RefreshErr\\WorkA\\stale.mp3',
        groupKey: folderA,
      );
      final keptInA = _track(
        'C:\\RefreshErr\\WorkA\\kept.mp3',
        groupKey: folderA,
      );
      final keptInB = _track(
        'C:\\RefreshErr\\WorkB\\b.mp3',
        groupKey: folderB,
      );
      library.addWatchedFolder(folderA);
      library.addWatchedFolder(folderB);
      library.addTracks([staleInA, keptInA, keptInB]);

      final scanner = LibraryScannerService(
        dataSource: _ThrowingSecondFolderScanDataSource(
          firstFolder: folderA,
          firstFolderTracks: [keptInA],
          throwingFolder: folderB,
        ),
      );

      await expectLater(
        scanner.refreshWatchedFolders(provider: library, labels: _scanLabels),
        throwsA(isA<StateError>()),
      );

      expect(
        library.library.map((track) => track.path),
        containsAll(<String>[staleInA.path, keptInA.path, keptInB.path]),
      );
    },
  );

  test(
    '#24 updateTrackDuration and updatePlaybackHistory stay safe during batch and sync tracksByGroup + SQLite',
    () async {
      library.configurePersistence(enabled: true);
      const group = 'C:\\BatchDur\\Work';
      final first = _track('C:\\BatchDur\\Work\\01.mp3', groupKey: group);
      final second = _track('C:\\BatchDur\\Work\\02.mp3', groupKey: group);
      library.addWatchedFolder(group);
      library.addTracks([first, second]);
      await library.flushPendingPersistence();

      // Remove the first track inside a batch so libraryIndexByPath for second is stale.
      await library.beginLibraryBatch(snapshotAllEntries: false);
      library.removeTracksByPath([first.path]);

      // Call with different casing on Windows; must not throw RangeError and must update canonical path.
      library.updateTrackDuration(
        'c:\\batchdur\\work\\02.mp3',
        const Duration(seconds: 95),
      );
      expect(
        library.trackByPath(second.path)?.duration,
        const Duration(seconds: 95),
      );
      expect(
        library
            .tracksInGroup(group)
            .firstWhere((track) => track.path == second.path)
            .duration,
        const Duration(seconds: 95),
      );

      await library.endLibraryBatch();
      await pumpEventQueue();
      expect(
        library.trackByPath(second.path)?.duration,
        const Duration(seconds: 95),
      );
      final persisted = await repo.loadTrackDetail(second.path);
      expect(persisted?.duration, const Duration(seconds: 95));

      final playedAt = DateTime(2026, 5, 1, 12);
      library.updatePlaybackHistory(
        trackPath: 'c:\\batchdur\\work\\02.mp3',
        position: const Duration(seconds: 40),
        now: playedAt,
        updatePlayedAt: true,
      );
      final groupTrack = library
          .tracksInGroup(group)
          .firstWhere((track) => track.path == second.path);
      expect(groupTrack.lastPlayedPosition, const Duration(seconds: 40));
      expect(groupTrack.lastPlayedAt, playedAt);
    },
  );

  test('folder retarget rolls back memory when library batch persistence fails', () async {
    var failCommit = false;
    final wrappedRepo = _InterceptingLibraryRepo(
      repo,
      onCommitLibraryBatch: () async {
        if (failCommit) throw StateError('simulated rename commit failure');
      },
    );
    final facade = LibraryFacade.create(databaseRepository: wrappedRepo)
      ..configureCoverArtworkRuntime(
        isActiveCoverKey: (_) => false,
        onActiveCoverChanged: () {},
      );
    addTearDown(facade.dispose);
    facade.configurePersistence(enabled: true);

    final tempRoot = await createTempTestDir('retarget_rollback_');
    final root = PathMatcher.normalize(tempRoot.path);
    final oldFolder = PathMatcher.normalize(path.join(root, 'Old'));
    final oldTrack = PathMatcher.normalize(path.join(oldFolder, '01.mp3'));
    Directory(oldFolder).createSync(recursive: true);
    File(oldTrack).writeAsBytesSync(const [1]);
    final track = _track(oldTrack, groupKey: oldFolder);
    facade.addWatchedLibrary(root);
    facade.addWatchedFolder(oldFolder);
    facade.addTracks([track]);
    facade.recordLibraryEntriesForTracks(root, [track], folderPaths: [oldFolder]);
    await facade.flushPendingPersistence();

    failCommit = true;
    final detail = AudioDetail.empty(
      AudioDetailTarget.libraryRootFolder(oldFolder),
    ).copyWith(workTitle: 'Old');
    await expectLater(
      facade.renameAudioDetailTargetToName(detail, 'New'),
      throwsStateError,
    );

    expect(Directory(oldFolder).existsSync(), isTrue);
    expect(Directory(path.join(root, 'New')).existsSync(), isFalse);
    expect(facade.trackByPath(oldTrack), isNotNull);
    final newTrack = PathMatcher.normalize(path.join(root, 'New', '01.mp3'));
    expect(facade.trackByPath(newTrack), isNull);
    expect(facade.libraryEntryForPath(root, oldTrack), isNotNull);
    expect(facade.libraryEntryForPath(root, newTrack), isNull);
  });

  test('single track retarget rolls back memory when path persistence fails', () async {
    var failReplace = false;
    final wrappedRepo = _InterceptingLibraryRepo(
      repo,
      onCommitLibraryBatch: () async {},
      onReplaceTrackPaths: (_) async {
        if (failReplace) throw StateError('simulated path replacement failure');
      },
    );
    final facade = LibraryFacade.create(databaseRepository: wrappedRepo)
      ..configureCoverArtworkRuntime(
        isActiveCoverKey: (_) => false,
        onActiveCoverChanged: () {},
      );
    addTearDown(facade.dispose);
    facade.configurePersistence(enabled: true);

    final tempRoot = await createTempTestDir('retarget_track_rollback_');
    final folder = PathMatcher.normalize(tempRoot.path);
    final oldTrack = PathMatcher.normalize(path.join(folder, '01.mp3'));
    File(oldTrack).writeAsBytesSync(const [1]);
    final track = _track(oldTrack, groupKey: folder);
    facade.addWatchedFolder(folder);
    facade.addTracks([track]);
    await facade.flushPendingPersistence();

    failReplace = true;
    await expectLater(
      facade.renameWorkEntryToName(
        libraryRootPath: folder,
        entryPath: oldTrack,
        targetName: '02',
        isMedia: true,
        isDirectory: false,
      ),
      throwsStateError,
    );

    expect(File(oldTrack).existsSync(), isTrue);
    expect(File(path.join(folder, '02.mp3')).existsSync(), isFalse);
    expect(facade.trackByPath(oldTrack), isNotNull);
    expect(facade.trackByPath(PathMatcher.normalize(path.join(folder, '02.mp3'))), isNull);
  });
  test(
    '#25 renaming work folder inside watched library retargets library_entries in memory and SQLite',
    () async {
      final tempRoot = await createTempTestDir('lib_retarget_test_');
      final libRoot = PathMatcher.normalize(tempRoot.path);
      final workDir = Directory(path.join(libRoot, 'RJ12345'))..createSync();
      final audioFile = File(path.join(workDir.path, '01.mp3'))
        ..writeAsBytesSync(const [1, 2, 3]);

      library.configurePersistence(enabled: true);
      final oldWorkPath = PathMatcher.normalize(workDir.path);
      final oldTrackPath = PathMatcher.normalize(audioFile.path);
      final track = _track(oldTrackPath, groupKey: oldWorkPath);

      library.addWatchedLibrary(libRoot);
      library.addWatchedFolder(oldWorkPath);
      library.addTracks([track]);
      library.recordLibraryEntriesForTracks(
        libRoot,
        [track],
        folderPaths: [oldWorkPath],
      );
      await library.flushPendingPersistence();

      final detail = AudioDetail.empty(
        AudioDetailTarget.libraryRootFolder(oldWorkPath),
      ).copyWith(workTitle: 'RJ12345');
      final result = await library.renameAudioDetailTargetToName(
        detail,
        'RJ12345_Renamed',
      );
      expect(result.renamed, isTrue);

      final expectedNewWork = PathMatcher.normalize(
        path.join(libRoot, 'RJ12345_Renamed'),
      );
      final expectedNewTrack = PathMatcher.normalize(
        path.join(expectedNewWork, '01.mp3'),
      );

      final memEntries = library.libraryEntriesForLibrary(libRoot);
      expect(
        memEntries.any(
          (entry) => PathMatcher.equalsNormalized(entry.path, expectedNewTrack),
        ),
        isTrue,
      );
      expect(
        memEntries.any(
          (entry) => PathMatcher.equalsNormalized(entry.path, oldTrackPath),
        ),
        isFalse,
      );

      final libEntries = await repo.loadLibraryEntries(libRoot);
      expect(
        libEntries.any(
          (entry) => PathMatcher.equalsNormalized(entry.path, expectedNewTrack),
        ),
        isTrue,
      );
      expect(
        libEntries.any(
          (entry) => PathMatcher.equalsNormalized(entry.path, oldTrackPath),
        ),
        isFalse,
      );
    },
  );

  test(
    '#26 applyStagedLibraryRefreshChunk does not resurrect Android SAF tracks under excluded folder',
    () async {
      const root = 'content://provider/tree/primary%3ALibrary';
      const excludedSub = '$root::WorkA/Bonus';
      const opaqueTrack = '$root/document/opaque-track-id-99';

      library.addWatchedLibrary(root);
      library.setLibraryFolderExcluded(root, excludedSub, true);

      final track = _track(opaqueTrack, groupKey: excludedSub);
      await library.beginStagedLibraryRefresh();
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: root,
        libraryRoot: root,
        tracks: [track],
        entryTracks: [track],
      );
      await library.finishStagedLibraryRefresh();

      expect(library.trackByPath(opaqueTrack), isNull);
    },
  );

  test(
    '#27 removing standalone watched folder permanently clears its exclusions in memory and SQLite',
    () async {
      library.configurePersistence(enabled: true);
      const folder = 'C:\\StandaloneExcl\\Work';
      const sub = 'C:\\StandaloneExcl\\Work\\Bonus';
      const trackA = 'C:\\StandaloneExcl\\Work\\01.mp3';
      const trackB = 'C:\\StandaloneExcl\\Work\\Bonus\\02.mp3';

      library.addWatchedFolder(folder);
      library.addTracks([
        _track(trackA, groupKey: folder),
        _track(trackB, groupKey: sub),
      ]);
      library.setLibraryFolderExcluded(folder, sub, true);
      library.setLibraryTrackExcluded(folder, trackA, true);
      await library.flushPendingPersistence();
      expect(library.hasLibraryExclusions(folder), isTrue);

      await library.removeFolder(folder);
      expect(library.hasLibraryExclusions(folder), isFalse);
      expect(library.isLibraryPathExcluded(folder, sub), isFalse);
      expect(library.isLibraryPathExcluded(folder, trackA), isFalse);

      // Reload from the same SQLite DB to confirm exclusions were persisted as cleared.
      final reloaded = LibraryFacade.create(databaseRepository: repo)
        ..configureCoverArtworkRuntime(
          isActiveCoverKey: (_) => false,
          onActiveCoverChanged: () {},
        );
      addTearDown(reloaded.dispose);
      await reloaded.loadPersistedState();
      expect(reloaded.hasLibraryExclusions(folder), isFalse);
    },
  );

  test(
    '#49 LibraryScanCoordinator rejects re-entrant invocation without dropping active scan post-processing',
    () async {
      final firstPending = Completer<LibraryScanOutcome>();
      final scanner = _ControllableScanner(
        onRefresh: () => firstPending.future,
        onAddFolder: () async => null,
      );
      final coordinator = LibraryScanCoordinator(scanner: scanner);
      final catalog = _FakeScanCatalog();
      addTearDown(coordinator.dispose);

      final activeRefresh = coordinator.refresh(
        catalog: catalog,
        labels: _scanLabels,
      );
      await pumpEventQueue();

      final reentrantOutcome = await coordinator.importFolder(
        catalog: catalog,
        labels: _scanLabels,
      );
      expect(reentrantOutcome?.code, LibraryScanOutcomeCode.alreadyRunning);
      expect(scanner.addFolderCalls, 0);
      expect(coordinator.state.phase, LibraryScanPhase.running);

      firstPending.complete(
        LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshAdded,
          source: 'refresh',
          details: const <String, Object?>{'count': 1},
        ),
      );
      final outcome = await activeRefresh;
      expect(outcome?.code, LibraryScanOutcomeCode.refreshAdded);
      expect(catalog.detailImportCount, 1);
      expect(catalog.durationBackfillCount, 1);
    },
  );

  test(
    '#50 cancelled _addLibraryFromPath rollback preserves existing entries across Windows casing',
    () async {
      const libRoot = 'C:\\CaseRollbackLib';
      const existingTrackPath = 'C:\\CaseRollbackLib\\WorkA\\01.mp3';
      const existingWork = 'C:\\CaseRollbackLib\\WorkA';
      library.recordLibraryEntriesForTracks(
        libRoot,
        [_track(existingTrackPath, groupKey: existingWork)],
        folderPaths: [existingWork],
      );

      final scanner = LibraryScannerService(
        dataSource: _FailingLibraryImportDataSource(
          selectedPath: 'c:\\caserollbacklib',
        ),
      );
      final outcome = await scanner.addLibrary(
        provider: library,
        labels: _scanLabels,
      );
      expect(outcome?.code, LibraryScanOutcomeCode.failed);

      final remaining = library.libraryEntriesForLibrary(libRoot);
      expect(
        remaining.any(
          (entry) =>
              PathMatcher.equalsNormalized(entry.path, existingTrackPath),
        ),
        isTrue,
      );
    },
  );

  test(
    '#51 renameWorkEntryToName retargets manual cover in _folderCoverSelections and AudioDetail',
    () async {
      final tempRoot = await createTempTestDir('cover_rename_test_');
      final workPath = PathMatcher.normalize(tempRoot.path);
      final oldCover = File(path.join(workPath, 'cover.jpg'))
        ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);

      library.configurePersistence(enabled: true);
      library.addWatchedFolder(workPath);

      final oldCoverNormalized = PathMatcher.normalize(oldCover.path);
      final savedCover = await library.setFolderManualCover(
        workPath,
        oldCoverNormalized,
      );
      expect(savedCover, isNotNull);

      // Trigger rename with mismatched casing on Windows (POSIX paths are case-sensitive).
      final renamed = await library.renameWorkEntryToName(
        libraryRootPath: workPath,
        entryPath: Platform.isWindows
            ? oldCoverNormalized.toLowerCase()
            : oldCoverNormalized,
        targetName: 'poster',
        isMedia: false,
        isDirectory: false,
      );
      final expectedNewCover = PathMatcher.normalize(
        path.join(workPath, 'poster.jpg'),
      );
      expect(PathMatcher.equalsNormalized(renamed, expectedNewCover), isTrue);

      final reloadedDetail = await library.loadAudioDetail(
        AudioDetailTarget.libraryRootFolder(workPath),
      );
      expect(
        PathMatcher.equalsNormalized(
          reloadedDetail.detail.cardCoverPath ?? '',
          expectedNewCover,
        ),
        isTrue,
      );
    },
  );

  test(
    '#53 LibraryEditTreeProjection deduplicates and retains Windows paths across casing differences',
    () async {
      const root = 'C:\\CaseEditLib';
      final request = LibraryEditTreeRequest(
        libraryPath: root,
        tracks: [
          _track(
            'C:\\CaseEditLib\\WorkA\\01.mp3',
            groupKey: 'C:\\CaseEditLib\\WorkA',
          ),
        ],
        diskTrackPaths: const ['c:\\caseeditlib\\worka\\01.mp3'],
        diskTrackPathSet: const {'c:\\caseeditlib\\worka\\01.mp3'},
        diskTrackParents: const {
          'c:\\caseeditlib\\worka\\01.mp3': 'c:\\caseeditlib\\worka',
        },
        liveFolders: const {'c:\\caseeditlib\\worka'},
        authoritative: true,
        excludedTracks: const [],
        excludedFolders: const [],
        entries: [
          LibraryEntry.folder(
            libraryPath: root,
            path: 'C:\\CaseEditLib\\WorkA',
            parentPath: root,
            state: LibraryEntryState.active,
            displayName: 'WorkA',
          ),
        ],
        childFolders: const ['C:\\CaseEditLib\\WorkA', 'c:\\caseeditlib\\worka'],
        restoringFolders: const [],
      );

      final snapshot = await request.project();
      expect(snapshot.nodes, hasLength(1));
      final folder = snapshot.nodes.single as LibraryEditFolderTreeNode;
      expect(folder.children, hasLength(1));
    },
  );

  test(
    '#55 pinned sorting and exportTimeSegmentLabels match Windows casing',
    () async {
      final nodeA = FolderNode('WorkA', 'C:\\PinnedLib\\WorkA');
      final nodeB = FolderNode('WorkB', 'C:\\PinnedLib\\WorkB');

      final payload = await LibrarySortRequest(
        nodes: [nodeA, nodeB],
        criterion: LibrarySortCriterion.name,
        ascending: true,
        groupByLibrary: false,
        pinnedPaths: const {'c:\\pinnedlib\\workb'},
      ).toPayload();
      final indices = buildLibrarySortedIndices(payload);
      expect(indices, [1, 0]);

      // Verify exportTimeSegmentLabels finds track case-insensitively.
      final tempDir = await createTempTestDir('seg_export_test_');
      final workPath = PathMatcher.normalize(tempDir.path);
      final trackPath = PathMatcher.normalize(path.join(workPath, '01.mp3'));
      File(trackPath).writeAsBytesSync(const [1, 2, 3]);
      library.addWatchedFolder(workPath);
      library.addTracks([_track(trackPath, groupKey: workPath)]);
      final exported = await library.exportTimeSegmentLabels(
        trackPath.toLowerCase(),
      );
      expect(exported, isTrue);
    },
  );

  test(
    'C2 concurrent catalog batches preserve both SQLite commits and reconcile handles commit failure cleanly',
    () async {
      final firstCommitGate = Completer<void>();
      var commitIndex = 0;
      var failNextCommit = false;
      final wrappedRepo = _InterceptingLibraryRepo(
        repo,
        onCommitLibraryBatch: () async {
          commitIndex++;
          if (commitIndex == 1) {
            await firstCommitGate.future;
          }
          if (failNextCommit) {
            failNextCommit = false;
            throw StateError('simulated commit failure');
          }
        },
      );
      final facade = LibraryFacade.create(databaseRepository: wrappedRepo)
        ..configureCoverArtworkRuntime(
          isActiveCoverKey: (_) => false,
          onActiveCoverChanged: () {},
        );
      addTearDown(facade.dispose);
      facade.configurePersistence(enabled: true);

      const folderA = 'C:\\ConcurrentBatch\\WorkA';
      const folderB = 'C:\\ConcurrentBatch\\WorkB';
      final trackA = _track('$folderA\\01.mp3', groupKey: folderA);
      final trackB = _track('$folderB\\02.mp3', groupKey: folderB);

      await facade.beginLibraryBatch();
      facade.addWatchedFolder(folderA, notify: false);
      facade.addTracks([trackA]);
      final firstEnd = facade.endLibraryBatch();

      // Request a second batch while the first batch is awaiting SQLite.
      final secondEnd = facade.beginLibraryBatch().then((_) {
        facade.addWatchedFolder(folderB, notify: false);
        facade.addTracks([trackB]);
        return facade.endLibraryBatch();
      });

      firstCommitGate.complete();
      await Future.wait(<Future<void>>[firstEnd, secondEnd]);

      final persistedTracks = await repo.loadStartupTracks();
      expect(
        persistedTracks.map((t) => t.path),
        containsAll([trackA.path, trackB.path]),
      );

      // Failed reconcileLibraryDiskSnapshot batch must not escape as unhandled error
      // and must release the path-mutation gate once done.
      const libRoot = 'C:\\ReconcileErrLib';
      const deletedWork = '$libRoot\\Deleted';
      facade.addWatchedLibrary(libRoot, notify: false);
      facade.addWatchedFolder(deletedWork, notify: false);
      await facade.flushPendingPersistence();

      failNextCommit = true;
      facade.reconcileLibraryDiskSnapshot(
        libRoot,
        LibraryEntryDiskSnapshot(
          audioFilePaths: const [],
          scannedFolderPaths: const {},
          authoritative: true,
        ),
      );
      await facade.flushPendingPersistence();
      expect(failNextCommit, isFalse);
      expect(facade.watchedFolders, contains(deletedWork));
      final scanGen = facade.tryBeginScan(source: libRoot);
      expect(scanGen, isNonZero);
      facade.finishScan(scanGen);
    },
  );

  test(
    'H14 removeFolder awaits excludeLibraryFolder so active tracks are removed before returning',
    () async {
      library.configurePersistence(enabled: true);
      const libRoot = 'C:\\AwaitExcludeLib';
      const workDir = '$libRoot\\Work1';
      final track = _track('$workDir\\01.mp3', groupKey: workDir);
      library.addWatchedLibrary(libRoot, notify: false);
      library.addWatchedFolder(workDir, notify: false);
      library.addTracks([track]);
      await library.flushPendingPersistence();

      final kind = await library.removeFolder(workDir);
      expect(kind, LibraryRemovalKind.libraryFolderRecoverable);
      // Immediately upon removeFolder completion, track must already be excluded & removed.
      expect(library.trackByPath(track.path), isNull);
      expect(library.isLibraryFolderExplicitlyExcluded(libRoot, workDir), isTrue);
    },
  );

  test(
    'H15 applyDlsiteMetadata preserves probed local duration when remote duration is null without overwriting local salesCount',
    () async {
      const workPath = 'C:\\MetaPreserve\\RJ123456';
      final target = AudioDetailTarget.libraryRootFolder(workPath);
      final initial = AudioDetail.empty(target).copyWith(
        duration: const Duration(minutes: 42),
        salesCount: 321,
      );
      await library.saveAudioDetail(initial);

      final result = await library.applyDlsiteMetadata(
        initial,
        DlsiteMetadata(
          rjCode: 'RJ123456',
          workTitle: 'Title',
          circleName: 'Circle',
          voiceActors: const ['CV'],
          tags: const ['Tag'],
          salesCount: 9876,
          rating: 4.8,
        ),
        saveCover: false,
        language: AppLanguage.en,
      );

      expect(result.detail.duration, const Duration(minutes: 42));
      expect(result.detail.salesCount, 321);

      final reloaded = await library.loadAudioDetail(target);
      expect(reloaded.detail.duration, const Duration(minutes: 42));
      expect(reloaded.detail.salesCount, 321);
    },
  );

  test(
    'H17 renaming single track with mismatched Windows casing succeeds without false conflict or SQLite crash',
    () async {
      final windowsLibrary = LibraryFacade.create(
        databaseRepository: repo,
        entryEditorService: _FakeWindowsRenameEntryEditorService(),
      )..configureCoverArtworkRuntime(
        isActiveCoverKey: (_) => false,
        onActiveCoverChanged: () {},
      );
      addTearDown(windowsLibrary.dispose);

      const workPath = r'C:\CaseTrackRen';
      const storedPath = r'C:\CaseTrackRen\TrackOne.mp3';

      windowsLibrary.configurePersistence(enabled: true);
      windowsLibrary.addWatchedFolder(workPath);
      windowsLibrary.addTracks([_track(storedPath, groupKey: workPath)]);
      await windowsLibrary.flushPendingPersistence();

      // Rename passing lowercase entryPath while DB/memory stores mixed-case Windows path.
      final renamed = await windowsLibrary.renameWorkEntryToName(
        libraryRootPath: workPath,
        entryPath: storedPath.toLowerCase(),
        targetName: 'TrackRenamed',
        isMedia: true,
        isDirectory: false,
      );
      final expectedNewPath = PathMatcher.normalize(
        path.windows.join(workPath, 'TrackRenamed.mp3'),
      );
      expect(PathMatcher.equalsNormalized(renamed, expectedNewPath), isTrue);
      expect(windowsLibrary.trackByPath(expectedNewPath), isNotNull);
      expect(await repo.loadTrackDetail(renamed), isNotNull);
      expect(await repo.loadTrackDetail(storedPath), isNull);
    },
  );

  test(
    'M19 DlsiteMetadataBatchSession.forLibrary reloads latest AudioDetail before applying metadata',
    () async {
      final stubMetadata = DlsiteMetadata(
        rjCode: 'RJ222222',
        workTitle: 'Updated Work',
        circleName: 'Circle',
        voiceActors: const ['VA'],
        tags: const ['Tag'],
      );
      final facade =
          LibraryFacade.create(
            databaseRepository: repo,
            metadataService: _StubDlsiteMetadataService(stubMetadata),
          )..configureCoverArtworkRuntime(
            isActiveCoverKey: (_) => false,
            onActiveCoverChanged: () {},
          );
      addTearDown(facade.dispose);

      const workPath = 'C:\\BatchLatest\\RJ222222';
      final target = AudioDetailTarget.libraryRootFolder(workPath);
      final staleDetail = AudioDetail.empty(
        target,
      ).copyWith(rjCode: 'RJ222222');
      // Persist fresher duration & manual cover after the batch entry snapshot was created.
      await facade.saveAudioDetail(
        staleDetail.copyWith(
          duration: const Duration(minutes: 55),
          cardCoverPath: '$workPath\\cover.jpg',
          cardCoverSelected: true,
        ),
      );
      final entry = AudioLibraryCategoryEntry(
        target: target,
        title: 'RJ222222',
        path: workPath,
        isFolder: true,
        detail: staleDetail,
        tracks: const [],
      );
      final session = DlsiteMetadataBatchSession.forLibrary(
        entries: [entry],
        library: facade,
        language: AppLanguage.en,
      );
      addTearDown(session.dispose);
      session.start();
      await Future<void>.delayed(Duration.zero);
      expect(session.confirmAllMatched(saveCover: false), 1);

      final result = await session.applyConfirmed();
      expect(result.savedCount, 1);

      final reloaded = await facade.loadAudioDetail(target);
      expect(reloaded.detail.workTitle, 'Updated Work');
      expect(reloaded.detail.duration, const Duration(minutes: 55));
      expect(reloaded.detail.cardCoverPath, '$workPath\\cover.jpg');
      expect(reloaded.detail.cardCoverSelected, isTrue);
    },
  );

  test(
    'LibraryService.addOrReplaceTracks keeps tracksByGroup consistent for duplicate and Windows-equivalent paths in one batch',
    () {
      final service = LibraryService();
      addTearDown(service.dispose);
      const groupA = r'C:\Library\GroupA';
      const groupB = r'C:\Library\GroupB';
      final first = _track(r'C:\Library\GroupA\Track.mp3', groupKey: groupA);
      final equivalent = _track(
        'c:/library/groupa/track.mp3',
        groupKey: groupB,
        duration: const Duration(seconds: 90),
      );
      final samePathAgain = _track(
        r'C:\Library\GroupA\Track.mp3',
        groupKey: groupB,
        duration: const Duration(seconds: 120),
      );

      service.addOrReplaceTracks(
        [first, equivalent, samePathAgain],
        persist: false,
        mergeExistingState: false,
      );

      expect(service.library, hasLength(1));
      expect(service.library.single.groupKey, groupB);
      expect(service.library.single.duration, const Duration(seconds: 120));
      expect(service.tracksByGroup[groupA], isNull);
      expect(service.tracksByGroup[groupB], hasLength(1));
      expect(
        service.tracksByGroup[groupB]!.single,
        same(service.library.single),
      );
      expect(service.groupOrder, [groupB]);
    },
  );

  test(
    'LibraryOrganizer.rootFolderPath falls back to the unindexed side when only one PathRootIndex is supplied',
    () {
      const organizer = LibraryOrganizer();
      const libRoot = r'C:\Libs\Main';
      const workDir = r'C:\Libs\Main\Work1\Disc1';
      const watchedDir = r'C:\Standalone\Work2';
      const watchedChild = r'C:\Standalone\Work2\Disc1';

      expect(
        PathMatcher.equalsNormalized(
          organizer.rootFolderPath(
            workDir,
            [watchedDir],
            watchedLibraries: [libRoot],
            watchedFoldersIndex: PathRootIndex([watchedDir]),
          ),
          r'C:\Libs\Main\Work1',
        ),
        isTrue,
      );
      expect(
        PathMatcher.equalsNormalized(
          organizer.rootFolderPath(
            watchedChild,
            [watchedDir],
            watchedLibraries: [libRoot],
            watchedLibrariesIndex: PathRootIndex([libRoot]),
          ),
          watchedDir,
        ),
        isTrue,
      );
    },
  );

  test(
    'a pending batch starts after rollback and commits only its own changes',
    () async {
      final firstCommitGate = Completer<void>();
      var commitIndex = 0;
      final wrappedRepo = _InterceptingLibraryRepo(
        repo,
        onCommitLibraryBatch: () async {
          commitIndex++;
          if (commitIndex == 1) {
            await firstCommitGate.future;
            throw StateError('first batch failed');
          }
        },
      );
      final facade = LibraryFacade.create(databaseRepository: wrappedRepo)
        ..configureCoverArtworkRuntime(
          isActiveCoverKey: (_) => false,
          onActiveCoverChanged: () {},
        );
      addTearDown(facade.dispose);
      facade.configurePersistence(enabled: true);

      const folderA = r'C:\RollbackGuard\WorkA';
      const folderB = r'C:\RollbackGuard\WorkB';
      final trackA = _track('$folderA\\01.mp3', groupKey: folderA);
      final trackB = _track('$folderB\\02.mp3', groupKey: folderB);

      await facade.beginLibraryBatch();
      facade.addWatchedFolder(folderA, notify: false);
      facade.addTracks([trackA]);
      final firstEnd = facade.endLibraryBatch();

      final secondEnd = facade.beginLibraryBatch().then((_) {
        expect(facade.trackByPath(trackA.path), isNull);
        facade.addWatchedFolder(folderB, notify: false);
        facade.addTracks([trackB]);
        return facade.endLibraryBatch();
      });

      firstCommitGate.complete();
      await expectLater(firstEnd, throwsStateError);
      await secondEnd;

      expect(facade.library.map((track) => track.path), [trackB.path]);
      expect(facade.watchedFolders, [folderB]);
      expect((await repo.loadStartupTracks()).map((track) => track.path), [
        trackB.path,
      ]);
      final settings = await repo.loadAppSettings(['watched_folders_v1']);
      expect(settings['watched_folders_v1'], contains('WorkB'));
      expect(settings['watched_folders_v1'], isNot(contains('WorkA')));
    },
  );

  test(
    'applyStagedLibraryRefreshChunk with entrySnapshot and empty entryTracks does not rebuild entries from tracks',
    () async {
      const root = r'C:\StagedEntries\Lib';
      final track = _track('$root\\Work\\01.mp3', groupKey: '$root\\Work');
      library.addWatchedLibrary(root, notify: false);
      final emptySnapshot = library.libraryEntrySnapshotForLibrary(root);

      final filteredOutEntryTracks = <MusicTrack>[];
      await library.beginStagedLibraryRefresh();
      library.applyStagedLibraryRefreshChunk(
        sourceFolderPath: root,
        libraryRoot: root,
        tracks: [track],
        entryTracks: filteredOutEntryTracks,
        entrySnapshot: emptySnapshot,
      );
      await library.finishStagedLibraryRefresh();

      expect(library.trackByPath(track.path), isNotNull);
      expect(library.libraryEntriesForLibrary(root), isEmpty);
    },
  );

  test(
    'WorkTextService combined Windows refresh invokes onCombinedImagesRefreshed',
    () async {
      if (!Platform.isWindows) return;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final dir = await Directory.systemTemp.createTemp('work_text_refresh_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      await File(path.join(dir.path, 'cover.jpg')).writeAsBytes(const [1, 2]);
      await File(path.join(dir.path, 'notes.txt')).writeAsString('hello');

      final refreshedFolders = <String>[];
      final service = WorkTextService(
        combineWindowsLocalDiscovery: true,
        onCombinedImagesRefreshed: refreshedFolders.add,
      );
      addTearDown(service.dispose);

      expect(service.canCombineWorkFiles(dir.path), isTrue);
      final initial = await service.findWorkFiles(dir.path);
      expect(initial.images, hasLength(1));
      expect(initial.texts, hasLength(1));
      expect(refreshedFolders, isEmpty);

      final refreshed = await service.findWorkFiles(dir.path, refresh: true);
      expect(refreshed.images, hasLength(1));
      expect(refreshedFolders, [dir.path]);
    },
  );

  test(
    'backfillMissingLibraryDurations imports sidecar backup even when a cover-only null-duration DB row exists',
    () async {
      final workDir = await Directory.systemTemp.createTemp(
        'backfill_sidecar_cover_row_',
      );
      addTearDown(() async {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      });
      final trackPath = path.join(workDir.path, '01.mp3');
      await File(trackPath).writeAsBytes(const [0]);
      final target = AudioDetailTarget.libraryRootFolder(workDir.path);
      // Write a sidecar doujin-audio.json backup with authored title & duration.
      await AudioDetailDocumentRepository(
        store: DefaultJsonDocumentStore(),
      ).saveExplicit(
        AudioDetail.empty(target).copyWith(
          workTitle: 'Recovered Sidecar',
          duration: const Duration(minutes: 3),
        ),
      );
      // Pre-populate a cover-only SQLite row (isEmpty == true, duration == null).
      await repo.upsert(
        AudioDetail.empty(
          target,
        ).copyWith(cardCoverPath: path.join(workDir.path, 'cover.jpg')),
      );

      library.addWatchedFolder(workDir.path, notify: false);
      library.addTracks([
        _track(
          trackPath,
          groupKey: workDir.path,
          duration: const Duration(minutes: 3),
        ),
      ], persist: false);

      await library.backfillMissingLibraryDurations();

      final loaded = await library.loadAudioDetail(target);
      expect(loaded.detail.workTitle, 'Recovered Sidecar');
      expect(loaded.detail.duration, const Duration(minutes: 3));
    },
  );
}

final class _ThrowingSecondFolderScanDataSource
    extends PlatformLibraryScanDataSource {
  _ThrowingSecondFolderScanDataSource({
    required this.firstFolder,
    required this.firstFolderTracks,
    required this.throwingFolder,
  });

  final String firstFolder;
  final List<MusicTrack> firstFolderTracks;
  final String throwingFolder;

  @override
  Future<bool> ensureReadPermissionForSources(Iterable<String> sources) async =>
      true;

  @override
  Future<bool> sourceExists(String sourcePath) async => true;

  @override
  Future<NativeScanResult> scanFolderChunked(
    String folderPath,
    FutureOr<bool> Function(FolderScanChunk chunk) onChunk, {
    void Function(FolderScanSessionEvent event)? onProgress,
  }) async {
    if (PathMatcher.equalsNormalized(folderPath, throwingFolder)) {
      throw StateError('Simulated unexpected scan failure');
    }
    final tracks = [
      for (final track in firstFolderTracks)
        ScannedTrack(
          path: track.path,
          displayName: track.displayName,
          groupKey: track.groupKey,
          groupTitle: track.groupTitle,
          groupSubtitle: track.groupSubtitle,
          isSingle: track.isSingle,
          isVideo: track.isVideo,
        ),
    ];
    final paths = {for (final track in firstFolderTracks) track.path};
    await onChunk(FolderScanChunk(tracks: tracks, paths: paths));
    return NativeScanResult.success(
      const <ScannedTrack>[],
      paths,
      completenessKnown: true,
    );
  }
}

final class _FailingLibraryImportDataSource
    extends PlatformLibraryScanDataSource {
  _FailingLibraryImportDataSource({required this.selectedPath});

  final String selectedPath;

  @override
  Future<String?> pickAudioFolder({required String dialogTitle}) async =>
      selectedPath;

  @override
  Future<bool> ensureReadPermissionForSources(Iterable<String> sources) async =>
      true;

  @override
  Future<bool> sourceExists(String sourcePath) async => true;

  @override
  Future<({List<String> folders, bool complete})> listImmediateChildFolders(
    String folderPath,
  ) async => (folders: const <String>[], complete: false);
}

final class _ControllableScanner extends LibraryScannerService {
  _ControllableScanner({required this.onRefresh, required this.onAddFolder});

  final Future<LibraryScanOutcome> Function() onRefresh;
  final Future<LibraryScanOutcome?> Function() onAddFolder;
  int addFolderCalls = 0;

  @override
  Future<LibraryScanOutcome> refreshWatchedFolders({
    required LibraryCatalog provider,
    required LibraryScanLabels labels,
    void Function(int generation)? onScanStarted,
  }) => onRefresh();

  @override
  Future<LibraryScanOutcome?> addFolder({
    required LibraryCatalog provider,
    required LibraryScanLabels labels,
  }) {
    addFolderCalls++;
    return onAddFolder();
  }
}

final class _FakeScanCatalog implements LibraryCatalog {
  int detailImportCount = 0;
  int durationBackfillCount = 0;

  @override
  Future<void> get scanIdle => Future<void>.value();

  @override
  void cancelScan() {}

  @override
  Future<AudioDetailBackupImportResult> importAudioDetailBackups({
    bool onlyMissing = false,
  }) async {
    detailImportCount++;
    return const AudioDetailBackupImportResult();
  }

  @override
  Future<void> backfillMissingLibraryDurations({
    Future<Duration?> Function(String path)? durationReader,
  }) async {
    durationBackfillCount++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _InterceptingLibraryRepo
    implements LibraryPersistenceRepository, AudioDetailStore {
  _InterceptingLibraryRepo(
    this._inner, {
    required this.onCommitLibraryBatch,
    this.onReplaceTrackPaths,
  });

  final SqliteLibraryRepository _inner;
  final Future<void> Function() onCommitLibraryBatch;
  final Future<void> Function(Map<String, MusicTrack> replacements)?
      onReplaceTrackPaths;

  @override
  Future<void> commitLibraryBatch({
    required List<MusicTrack> tracks,
    required List<LibraryEntry> entries,
    required Map<String, String> catalogSettings,
    List<String> removedTrackPaths = const [],
    Map<String, List<String>> removedEntryPaths = const {},
  }) async {
    await onCommitLibraryBatch();
    await _inner.commitLibraryBatch(
      tracks: tracks,
      entries: entries,
      catalogSettings: catalogSettings,
      removedTrackPaths: removedTrackPaths,
      removedEntryPaths: removedEntryPaths,
    );
  }

  @override
  Future<void> replaceTrackPaths(Map<String, MusicTrack> replacements) async {
    await onReplaceTrackPaths?.call(replacements);
    await _inner.replaceTrackPaths(replacements);
  }

  @override
  Future<MusicTrack?> loadTrackDetail(String path) =>
      _inner.loadTrackDetail(path);

  @override
  Future<Map<String, MusicTrack>> loadTrackDetails(Iterable<String> paths) =>
      _inner.loadTrackDetails(paths);

  @override
  Future<void> retargetTimeSegmentLabelsWithinPath({
    required String oldRoot,
    required String newRoot,
  }) => _inner.retargetTimeSegmentLabelsWithinPath(
    oldRoot: oldRoot,
    newRoot: newRoot,
  );

  @override
  Future<void> retargetTimeSegmentLabels({
    required String oldTrackKey,
    required String newTrackKey,
  }) => _inner.retargetTimeSegmentLabels(
    oldTrackKey: oldTrackKey,
    newTrackKey: newTrackKey,
  );

  @override
  Future<List<MusicTrack>> loadStartupTracks() => _inner.loadStartupTracks();

  @override
  Future<Iterable<LibraryEntry>> loadAllLibraryEntries() =>
      _inner.loadAllLibraryEntries();

  @override
  Future<Map<String, String?>> loadAppSettings(List<String> keys) =>
      _inner.loadAppSettings(keys);

  @override
  Future<void> upsertCatalogTracks(List<MusicTrack> tracks) =>
      _inner.upsertCatalogTracks(tracks);

  @override
  Future<void> upsertLibraryEntries(
    List<LibraryEntry> entries, {
    int? scanGeneration,
  }) => _inner.upsertLibraryEntries(entries, scanGeneration: scanGeneration);

  @override
  Future<AudioDetail?> load(AudioDetailTarget target) => _inner.load(target);

  @override
  Future<List<AudioDetail>> loadMany(Iterable<AudioDetailTarget> targets) =>
      _inner.loadMany(targets);

  @override
  Future<void> upsert(AudioDetail detail) => _inner.upsert(detail);

  @override
  Future<void> delete(AudioDetailTarget target) => _inner.delete(target);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StubDlsiteMetadataService extends DlsiteMetadataService {
  _StubDlsiteMetadataService(this.metadata);

  final DlsiteMetadata metadata;

  @override
  Future<DlsiteMetadata> fetchByRjCode(
    String rjCode, {
    AppLanguage language = AppLanguage.ja,
  }) async => metadata;
}

final class _FakeWindowsRenameEntryEditorService
    extends LibraryEntryEditorService {
  @override
  Future<String?> renameEntry(
    String entryPath,
    String safeName, {
    required bool isDirectory,
    Future<void> Function(String oldPath, String newPath)? beforeLocalRename,
    void Function(String name)? onRenamedInPlace,
  }) async {
    final oldPath = PathMatcher.normalize(entryPath);
    final newPath = isDirectory
        ? path.windows.join(path.windows.dirname(oldPath), safeName)
        : path.windows.join(
            path.windows.dirname(oldPath),
            '$safeName${path.windows.extension(oldPath)}',
          );
    if (oldPath == newPath) return oldPath;
    await beforeLocalRename?.call(oldPath, newPath);
    return newPath;
  }
}
