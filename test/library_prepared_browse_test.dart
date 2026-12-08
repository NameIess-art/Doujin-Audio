import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_entries.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/presentation/browse_page_scroll.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/presentation/library_card_artwork.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/library/presentation/library_tree_list.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/app_runtime_test_fixture.dart';

LibraryWorkRecord work(
  int index, {
  List<LibraryWorkEntry> entries = const [],
}) => LibraryWorkRecord(
  target: AudioDetailTarget.libraryRootFolder('C:/Library/Work $index'),
  sourceRoot: 'C:/Library',
  title: 'Work $index',
  trackCount: 1,
  durationMs: 1234,
  hasSubtitle: true,
  sourceFingerprint: 'version 1',
  entries: entries,
);

void main() {
  for (final mode in WorkLibraryDisplayMode.values) {
    testWidgets(
      'prepared $mode scroll reuses restored cards without page reads or list rebuilds',
      (tester) async {
        setTestViewport(tester, const Size(450, 650));
        SharedPreferences.setMockInitialValues({});
        late Database db;
        late _CountingWorkRepository store;
        late LibraryFacade library;
        await tester.runAsync(() async {
          sqfliteFfiInit();
          db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
          await AppDatabase.createSchemaForTest(db);
          store = _CountingWorkRepository(database: AppDatabase.test(db));
          await store.replaceWorkIndex(List.generate(200, work));
          await store.upsertMany([
            for (var index = 0; index < 200; index++)
              AudioDetail.empty(work(index).target).copyWith(
                workTitle: 'Prepared title $index',
                voiceActors: ['Actor $index'],
              ),
          ]);
          final service = LibraryService();
          library = LibraryFacade.create(
            databaseRepository: store,
            workIndexStore: store,
            service: service,
            jsonDocumentStore: TestJsonDocumentStore(),
            coverArtworkCacheService: CoverArtworkCacheService(
              libraryService: service,
            ),
          );
          await library.loadPersistedState();
          // Freeze the restored projection for this browse test; the separately
          // tested catalog preparation must not replace these seeded records.
          service.libraryDerivedGeneration++;
        });
        final fixture = AppRuntimeWidgetTestFixture(
          configureSettingsRepository: (settings) {
            settings.workLibraryDisplayMode = mode;
          },
        );
        final scroll = ScrollController();
        final nodes = library.preparedWorkNodes;
        expect(nodes, hasLength(200));
        await tester.pumpWidget(
          fixture.build(
            BrowsePageScroll(
              pageKey: 'prepared-scroll',
              controller: scroll,
              child: LibraryTreeList(
                tree: nodes,
                structureRevision: library.structureRevision,
                selectedPaths: const {},
                isSelectionMode: false,
                scrollController: scroll,
                i18n: fixture.languageProvider,
                topPadding: 12,
                bottomPadding: 20,
                cacheExtent: 0,
                physics: const ClampingScrollPhysics(),
                loadFolder: (_) async => null,
                currentStructureRevision: () => library.structureRevision,
                onLongPress: (_) {},
                onToggleSelect: (_) {},
              ),
            ),
            overrides: [libraryFacadeProvider.overrideWithValue(library)],
          ),
        );
        // Projection work intentionally yields outside the frame.
        for (var attempt = 0; attempt < 100; attempt++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          if (find.byType(PreparedLibraryCardScope).evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(find.text('Actor 0', findRichText: true), findsOneWidget);
        final first = tester.widget<PreparedLibraryCardScope>(
          find.byType(PreparedLibraryCardScope).first,
        );
        expect(first.work, same(library.resolvedPreparedWork(work(0).target)));
        final list = tester.element(find.byType(LibraryTreeList));
        var listBuilds = 0;
        final previousHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousHook?.call(element, builtOnce);
          if (identical(element, list)) listBuilds++;
        };
        try {
          for (var offset = 800.0; offset <= 12000; offset += 800) {
            scroll.jumpTo(offset);
            await tester.pump(const Duration(milliseconds: 16));
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          expect(find.text('Actor 0', findRichText: true), findsOneWidget);
          expect(store.targetBatchReads, 0);
          expect(listBuilds, 0);
          expect(tester.takeException(), isNull);
        } finally {
          debugOnRebuildDirtyWidget = previousHook;
          await tester.pumpWidget(const SizedBox.shrink());
          scroll.dispose();
          fixture.dispose();
          await tester.runAsync(() async {
            await library.dispose();
            await db.close();
          });
        }
      },
      variant: kBothPlatforms,
    );
  }

  test(
    'indexed detail reads one parent and reuses the completed directory',
    () async {
      const opaqueAudio = 'content://provider/tree/root/document/opaque_92';
      const entries = [
        LibraryWorkEntry(
          sourcePath: opaqueAudio,
          relativePath: 'Audio/Track 2.wav',
          parentPath: 'Audio',
          name: 'Track 2.wav',
          kind: LibraryWorkEntryKind.audio,
          durationMs: 1234,
          sizeBytes: 98765,
        ),
        LibraryWorkEntry(
          sourcePath: 'content://provider/tree/root/document/opaque_37',
          displayPath: 'C:/Cache/original.jpg',
          thumbnailPath: 'C:/Cache/thumb.jpg',
          relativePath: 'Audio/cover.jpg',
          parentPath: 'Audio',
          name: 'cover.jpg',
          kind: LibraryWorkEntryKind.image,
        ),
      ];
      final requestedParents = <String>[];
      var completeReads = 0;
      final source = IndexedLocalWorkDirectory(
        work: work(0),
        loadEntries: (parent) async {
          requestedParents.add(parent);
          return entries;
        },
        loadCompleteEntries: () async {
          completeReads++;
          return entries;
        },
      );
      final path = source.atPath(['Audio']);
      final directory = await path.load();
      final rows = directory.entriesAt(['Audio']);
      expect(requestedParents, ['Audio']);
      expect(completeReads, 0);
      expect(rows.first.track?.path, opaqueAudio);
      expect(rows.first.duration, const Duration(milliseconds: 1234));
      expect(rows.last.thumbnailPath, 'C:/Cache/thumb.jpg');
      expect(rows.last.fullPathOrUrl, entries.last.sourcePath);
      expect(rows.last.imageItem?.path, 'C:/Cache/original.jpg');
      expect(directory.hasSubtitle, isTrue);
      expect(await path.load(), same(directory));
      expect(requestedParents, ['Audio']);
      await source.loadComplete();
      await source.loadComplete();
      expect(completeReads, 1);
    },
  );
}

class _CountingWorkRepository extends SqliteLibraryRepository {
  _CountingWorkRepository({required super.database});

  int targetBatchReads = 0;

  @override
  Future<List<LibraryWorkRecord>> loadWorkCardsForTargets(
    Iterable<AudioDetailTarget> targets,
  ) {
    targetBatchReads++;
    return super.loadWorkCardsForTargets(targets);
  }
}
