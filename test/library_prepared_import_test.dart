import 'dart:io';

import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_scan_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_scan_models.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/app_runtime_test_fixture.dart' show TestJsonDocumentStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'real folder refresh persists playable audio and attachment entries',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      sqfliteFfiInit();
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
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      await AppDatabase.createSchemaForTest(db);
      final store = SqliteLibraryRepository(database: AppDatabase.test(db));
      final gateway = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );
      final service = LibraryService();
      final artwork = CoverArtworkCacheService(
        libraryService: service,
        fileCacheGateway: gateway,
        persistentDirectory: () async => temp,
        temporaryDirectory: () async => temp,
      );
      final library = LibraryFacade.create(
        databaseRepository: store,
        workIndexStore: store,
        jsonDocumentStore: TestJsonDocumentStore(),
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
    },
    skip: !Platform.isWindows,
  );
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
