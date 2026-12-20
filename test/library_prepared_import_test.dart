import 'dart:io';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/audio_detail_cache_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_entry_editor_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_scan_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_scan_models.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart' show TestJsonDocumentStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'real folder import persists entries and updates covers without a rescan',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('prepared-work-test-');
      addTearDown(() => temp.delete(recursive: true));
      final root = await Directory(path.join(temp.path, 'media')).create();
      final work = await Directory(
        path.join(root.path, 'RJ123456 Demo'),
      ).create();
      final notes = await Directory(path.join(work.path, 'notes')).create();
      final note = await File(
        path.join(notes.path, 'script.txt'),
      ).writeAsString('Script');
      final wav = await File(
        path.join(work.path, '01.wav'),
      ).writeAsBytes(_pcmWav());
      final db = await SqliteDatabase.open(inMemoryDatabasePath);
      addTearDown(db.close);
      await AppDatabase.createSchemaForTest(db);
      final store = _WorkIndexRepository(database: AppDatabase.test(db));
      final gateway = _ThumbnailGateway();
      final details = AudioDetailCacheService(
        repository: AudioDetailRepository(
          databaseRepository: store,
          jsonDocumentStore: TestJsonDocumentStore(),
        ),
      );
      final service = LibraryService();
      final artwork = CoverArtworkCacheService(
        libraryService: service,
        audioDetailCacheService: details,
        fileCacheGateway: gateway,
        persistentDirectory: () async => temp,
        temporaryDirectory: () async => temp,
      );
      final library = LibraryFacade.create(
        databaseRepository: store,
        workIndexStore: store,
        detailCacheService: details,
        fileCacheGateway: gateway,
        service: service,
        coverArtworkCacheService: artwork,
      );
      addTearDown(library.dispose);
      final scan = LibraryScanCoordinator();
      addTearDown(scan.dispose);
      await library.loadPersistedState();
      library.addWatchedLibrary(root.path);
      final result = await scan.refresh(
        catalog: library,
        labels: const LibraryScanLabels(
          chooseMusicFolder: 'Folder',
          chooseLibraryFolder: 'Library',
          chooseAudioFiles: 'Audio',
          importedFiles: 'Imported',
          manuallySelectedFiles: 'Selected',
        ),
      );
      expect(scan.state.phase, LibraryScanPhase.success);
      expect(result?.addedCount, 1);
      final record = (await library.loadPreparedWorkCards(limit: 40)).single;
      expect(record.trackCount, 1);
      final entries = await library.loadPreparedWorkDirectory(record.target);
      expect(entries.map((entry) => entry.kind), [
        LibraryWorkEntryKind.folder,
        LibraryWorkEntryKind.audio,
      ]);
      // Simulate a temporarily disconnected source after the import. Browsing
      // still reads the committed references and never enumerates these files.
      await note.delete();
      await wav.delete();
      final attachments = await library.loadPreparedWorkDirectory(
        record.target,
        parentPath: 'notes',
      );
      expect(attachments.single.name, 'script.txt');
      expect(
        path.basename(
          (await library.loadPreparedWorkTracks(record.target)).single.path,
        ),
        '01.wav',
      );
      expect((await library.loadLibraryTree()).single.name, record.title);

      final browseNodes = library.preparedWorkNodes;
      final updates = <LibraryWorkRecord?>[];
      final unrelatedUpdates = <LibraryWorkRecord?>[];
      final targetSubscription = library
          .watchPreparedWork(record.target)
          .listen(updates.add);
      final unrelatedSubscription = library
          .watchPreparedWork(
            AudioDetailTarget.libraryRootFolder(
              path.join(root.path, 'Unrelated'),
            ),
          )
          .listen(unrelatedUpdates.add);
      addTearDown(targetSubscription.cancel);
      addTearDown(unrelatedSubscription.cancel);
      final cover = await File(
        path.join(work.path, 'selected.jpg'),
      ).writeAsString('first cover');
      await library.setFolderManualCover(work.path, cover.path);
      final first = library.resolvedPreparedWork(record.target)!;
      expect(await File(first.thumbnailPath!).readAsString(), 'first cover');

      // Saving over the same file does not emit a detail change because the
      // persisted selection path is identical.
      await cover.writeAsString('replacement cover with a different size');
      await library.setFolderManualCover(work.path, cover.path);
      final updated = library.resolvedPreparedWork(record.target)!;
      expect(updated.thumbnailPath, isNot(first.thumbnailPath));
      expect(
        await File(updated.thumbnailPath!).readAsString(),
        'replacement cover with a different size',
      );
      expect(library.preparedWorkNodes, same(browseNodes));
      expect(updates.map((value) => value?.thumbnailPath), [
        record.thumbnailPath,
        first.thumbnailPath,
        updated.thumbnailPath,
      ]);
      expect(unrelatedUpdates, [null]);
      final persisted = (await library.loadPreparedWork(record.target))!;
      expect(persisted.thumbnailPath, updated.thumbnailPath);
      expect(
        persisted.entries.map((entry) => entry.name),
        contains('script.txt'),
      );
      expect(library.isScanning, isFalse);

      await wav.writeAsBytes(_pcmWav());
      await note.writeAsString('Script');
      final renamedCover = await library.renameWorkEntryToName(
        libraryRootPath: work.path,
        entryPath: cover.path,
        targetName: 'Front cover',
        isMedia: false,
        isDirectory: false,
      );
      final current = library.resolvedPreparedWork(record.target)!;
      expect(current.coverPath, renamedCover);
      expect(
        await File(current.thumbnailPath!).readAsString(),
        'replacement cover with a different size',
      );
      expect(
        (await library.loadPreparedWorkDirectory(
          record.target,
        )).map((entry) => entry.name),
        contains('Front cover.jpg'),
      );
      final migratedPaths = <(String, String)>[];
      store.failIndexWrites = true;
      final renamed = await library.renameAudioDetailTargetToName(
        (await library.loadAudioDetail(record.target)).detail,
        'Renamed',
        onRenamed: (oldPath, newPath) async {
          migratedPaths.add((oldPath, newPath));
        },
      );
      final renamedPath = renamed.detail.target.targetPath;
      expect(renamed.renamed, isTrue);
      expect(migratedPaths, [(record.target.targetPath, renamedPath)]);
      expect(await Directory(renamedPath).exists(), isTrue);
      expect(library.resolvedPreparedWork(record.target), isNull);
      expect(library.trackByPath(path.join(renamedPath, '01.wav')), isNotNull);
      expect((await library.loadLibraryTree()).single.path, renamedPath);

      store.failIndexWrites = false;
      await library.prepareLibraryWorks();
      expect(library.resolvedPreparedWork(renamed.detail.target), isNotNull);
      expect(await library.loadPreparedWork(record.target), isNull);

      service.addOrReplaceTracks(
        [service.library.single.copyWith(tags: const ['live tag'])],
        persist: false,
        mergeExistingState: false,
      );
      final narrowed = await library.searchPreparedLibraryTree('Renamed');
      expect((narrowed!.single as FolderNode).allTracks.single.tags, [
        'live tag',
      ]);
    },
    skip: !Platform.isWindows,
  );

  test(
    'opaque SAF child can be renamed while keeping the document URI',
    () async {
      SharedPreferences.setMockInitialValues({});
      final db = await SqliteDatabase.open(inMemoryDatabasePath);
      addTearDown(db.close);
      await AppDatabase.createSchemaForTest(db);
      final store = SqliteLibraryRepository(database: AppDatabase.test(db));
      final gateway = _SafRenameGateway();
      final library = LibraryFacade.create(
        databaseRepository: store,
        fileCacheGateway: gateway,
        entryEditorService: LibraryEntryEditorService(
          fileCacheGateway: gateway,
        ),
        jsonDocumentStore: TestJsonDocumentStore(),
      );
      library.configureCoverArtworkRuntime(
        isActiveCoverKey: (_) => false,
        onActiveCoverChanged: () {},
      );
      addTearDown(library.dispose);
      final track = MusicTrack(
        path: _SafRenameGateway.audio,
        displayName: 'Old name',
        groupKey: _SafRenameGateway.root,
        groupTitle: 'Old folder',
        groupSubtitle: '',
        isSingle: false,
      );
      await store.saveAllTracks([track]);
      await library.loadPersistedState();
      final renamed = await library.renameWorkEntryToName(
        libraryRootPath: _SafRenameGateway.root,
        entryPath: track.path,
        targetName: 'New name',
        isMedia: true,
        isDirectory: false,
      );
      expect(renamed, track.path);
      expect(library.trackByPath(track.path)?.displayName, 'New name');
      expect(
        (await store.loadTrackDetail(track.path))?.displayName,
        'New name',
      );
      final target = AudioDetailTarget.libraryRootFolder(
        _SafRenameGateway.root,
      );
      final root = await library.renameAudioDetailTargetToName(
        AudioDetail.empty(target),
        'New folder',
      );
      expect(root.renamed, isTrue);
      expect(root.detail.target, target);
      expect(library.trackByPath(track.path)?.groupTitle, 'New folder');
      expect((await library.loadLibraryTree()).single.name, 'New folder');
      await expectLater(
        library.renameWorkEntryToName(
          libraryRootPath: _SafRenameGateway.root,
          entryPath: 'content://provider/tree/root/document/outsider',
          targetName: 'Invalid',
          isMedia: false,
          isDirectory: false,
        ),
        throwsA(
          isA<AudioDetailRenameException>().having(
            (error) => error.reason,
            'reason',
            'invalidTarget',
          ),
        ),
      );
      expect(gateway.renames, 2);
    },
  );
}

class _SafRenameGateway extends FileCachePlatformGateway {
  static const root = 'content://provider/tree/root/document/opaque-root';
  static const audio = 'content://provider/tree/root/document/opaque-audio';
  int renames = 0;

  @override
  Future<List<Map<String, Object?>>> discoverWorkSourcePaths(
    String folder,
  ) async {
    expect(folder, root);
    return [
      {'path': audio, 'relativePath': 'New name.wav', 'isDirectory': false},
    ];
  }

  @override
  Future<Map<String, Object?>?> renameDocument({
    required String path,
    required String name,
    bool preserveExtension = false,
  }) async {
    renames++;
    return {'path': path, 'name': preserveExtension ? '$name.wav' : name};
  }
}

class _WorkIndexRepository extends SqliteLibraryRepository {
  _WorkIndexRepository({required super.database});

  bool failIndexWrites = false;

  @override
  Future<void> replaceWorkIndex(
    Iterable<LibraryWorkRecord> works, {
    Iterable<AudioDetailTarget> removedTargets = const [],
    void Function()? checkCurrent,
  }) async {
    if (failIndexWrites) throw StateError('Injected prepared index failure');
    await super.replaceWorkIndex(
      works,
      removedTargets: removedTargets,
      checkCurrent: checkCurrent,
    );
  }
}

class _ThumbnailGateway extends FileCachePlatformGateway {
  _ThumbnailGateway() : super(isAndroid: () => false, isWindows: () => true);

  @override
  Future<bool> createImageThumbnail({
    required String source,
    required String destination,
    required int maxEdge,
    int quality = 88,
  }) async {
    await File(source).copy(destination);
    return true;
  }
}

Uint8List _pcmWav() {
  const frames = 8000;
  final out = Uint8List(44 + frames * 2);
  final data = ByteData.sublistView(out);
  out.setRange(0, 4, 'RIFF'.codeUnits);
  data.setUint32(4, out.length - 8, Endian.little);
  out.setRange(8, 16, 'WAVEfmt '.codeUnits);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, frames, Endian.little);
  data.setUint32(28, frames * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  out.setRange(36, 40, 'data'.codeUnits);
  data.setUint32(40, frames * 2, Endian.little);
  return out;
}
