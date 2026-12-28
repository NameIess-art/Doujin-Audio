import 'dart:async';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/features/library/presentation/library_search_all_results.dart';
import 'package:doujin_audio/features/library/presentation/library_view_models.dart';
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
          db = await SqliteDatabase.open(inMemoryDatabasePath);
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

  testWidgets(
    'PreparedLibraryCardScope receives live updates via listenPreparedWork and unsubscribes on unmount',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Database db;
      late _CountingWorkRepository store;
      late LibraryFacade library;
      final target = work(0).target;
      const trackPath = 'C:/Library/Work 0/track.mp3';
      await tester.runAsync(() async {
        db = await SqliteDatabase.open(inMemoryDatabasePath);
        await AppDatabase.createSchemaForTest(db);
        store = _CountingWorkRepository(database: AppDatabase.test(db));
        await store.replaceWorkIndex([work(0)]);
        await store.upsertMany([
          AudioDetail.empty(target).copyWith(workTitle: 'Initial Title'),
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
        service.libraryDerivedGeneration++;
        service.addTracks(
          [
            testMusicTrack(
              name: 'Track 0',
              path: trackPath,
              groupKey: target.targetPath,
              groupTitle: 'Work 0',
            ),
          ],
          persist: false,
        );
      });
      final resolvedInitial = library.resolvedPreparedWork(target)!;
      final normalizedPath = resolvedInitial.target.targetPath;
      final fixture = AppRuntimeWidgetTestFixture();
      var observedTitle = '';
      int? observedPlayedAtMs;
      var childBuilds = 0;
      await tester.pumpWidget(
        fixture.build(
          PreparedLibraryCardScope.forTarget(
            target: resolvedInitial.target,
            facade: library,
            child: Builder(
              builder: (context) {
                childBuilds++;
                final prepared = PreparedLibraryCardScope.forPath(
                  context,
                  normalizedPath,
                );
                observedTitle = prepared?.detail?.workTitle ?? '';
                observedPlayedAtMs = prepared?.lastPlayedAtMs;
                return Text(observedTitle);
              },
            ),
          ),
          overrides: [libraryFacadeProvider.overrideWithValue(library)],
        ),
      );
      expect(observedTitle, 'Initial Title');
      expect(observedPlayedAtMs, isNull);
      expect(childBuilds, 1);

      final notifications = <LibraryWorkRecord?>[];
      final cancel = library.listenPreparedWork(
        resolvedInitial.target,
        notifications.add,
      );
      final playedAt = DateTime.utc(2026, 12, 28, 12);
      library.updatePlaybackHistory(
        trackPath: trackPath,
        position: const Duration(seconds: 5),
        now: playedAt,
        updatePlayedAt: true,
      );
      await tester.pump();
      expect(observedPlayedAtMs, playedAt.millisecondsSinceEpoch);
      expect(childBuilds, 2);
      expect(notifications, hasLength(1));
      cancel();

      await tester.pumpWidget(const SizedBox.shrink());
      final later = DateTime.utc(2026, 12, 28, 13);
      library.updatePlaybackHistory(
        trackPath: trackPath,
        position: const Duration(seconds: 10),
        now: later,
        updatePlayedAt: true,
      );
      await tester.pump();
      expect(notifications, hasLength(1));
      expect(childBuilds, 2);

      fixture.dispose();
      await tester.runAsync(() async {
        await library.dispose();
        await db.close();
      });
    },
  );

  testWidgets(
    'PreparedLibraryCardScope rebinds across facade swaps, implicit overrides, and target changes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Database dbA;
      late Database dbB;
      late LibraryFacade libraryA;
      late LibraryFacade libraryB;
      final target0 = work(0).target;
      final target1 = work(1).target;
      const track0Path = 'C:/Library/Work 0/track.mp3';
      const track1Path = 'C:/Library/Work 1/track.mp3';
      await tester.runAsync(() async {
        dbA = await SqliteDatabase.open(inMemoryDatabasePath);
        dbB = await SqliteDatabase.open(inMemoryDatabasePath);
        await AppDatabase.createSchemaForTest(dbA);
        await AppDatabase.createSchemaForTest(dbB);
        final storeA = _CountingWorkRepository(database: AppDatabase.test(dbA));
        final storeB = _CountingWorkRepository(database: AppDatabase.test(dbB));
        await storeA.replaceWorkIndex([work(0), work(1)]);
        await storeA.upsertMany([
          AudioDetail.empty(target0).copyWith(workTitle: 'Facade A Work 0'),
          AudioDetail.empty(target1).copyWith(workTitle: 'Facade A Work 1'),
        ]);
        await storeB.replaceWorkIndex([work(0)]);
        await storeB.upsertMany([
          AudioDetail.empty(target0).copyWith(workTitle: 'Facade B Work 0'),
        ]);
        final serviceA = LibraryService();
        final serviceB = LibraryService();
        libraryA = LibraryFacade.create(
          databaseRepository: storeA,
          workIndexStore: storeA,
          service: serviceA,
          jsonDocumentStore: TestJsonDocumentStore(),
          coverArtworkCacheService: CoverArtworkCacheService(
            libraryService: serviceA,
          ),
        );
        libraryB = LibraryFacade.create(
          databaseRepository: storeB,
          workIndexStore: storeB,
          service: serviceB,
          jsonDocumentStore: TestJsonDocumentStore(),
          coverArtworkCacheService: CoverArtworkCacheService(
            libraryService: serviceB,
          ),
        );
        await libraryA.loadPersistedState();
        serviceA.libraryDerivedGeneration++;
        await libraryB.loadPersistedState();
        serviceB.libraryDerivedGeneration++;
        serviceA.addTracks([
          testMusicTrack(
            name: 'Track 0',
            path: track0Path,
            groupKey: target0.targetPath,
            groupTitle: 'Work 0',
          ),
          testMusicTrack(
            name: 'Track 1',
            path: track1Path,
            groupKey: target1.targetPath,
            groupTitle: 'Work 1',
          ),
        ], persist: false);
        serviceB.addTracks([
          testMusicTrack(
            name: 'Track 0',
            path: track0Path,
            groupKey: target0.targetPath,
            groupTitle: 'Work 0',
          ),
        ], persist: false);
      });
      final resolved0 = libraryA.resolvedPreparedWork(target0)!.target;
      final resolved1 = libraryA.resolvedPreparedWork(target1)!.target;
      final fixture = AppRuntimeWidgetTestFixture();
      var observedTitle = '';
      int? observedPlayedAtMs;

      Widget buildHost({
        required AudioDetailTarget target,
        required LibraryFacade? explicitFacade,
        required LibraryFacade providerFacade,
      }) => fixture.build(
        PreparedLibraryCardScope.forTarget(
          target: target,
          facade: explicitFacade,
          child: Builder(
            builder: (context) {
              final prepared = PreparedLibraryCardScope.forPath(
                context,
                target.targetPath,
              );
              observedTitle = prepared?.detail?.workTitle ?? '';
              observedPlayedAtMs = prepared?.lastPlayedAtMs;
              return Text(observedTitle);
            },
          ),
        ),
        overrides: [libraryFacadeProvider.overrideWithValue(providerFacade)],
      );

      // 1. Explicit facade A -> explicit facade B.
      await tester.pumpWidget(
        buildHost(
          target: resolved0,
          explicitFacade: libraryA,
          providerFacade: libraryA,
        ),
      );
      expect(observedTitle, 'Facade A Work 0');

      await tester.pumpWidget(
        buildHost(
          target: resolved0,
          explicitFacade: libraryB,
          providerFacade: libraryA,
        ),
      );
      expect(observedTitle, 'Facade B Work 0');

      // 2. Explicit facade B -> implicit (null) resolves watched provider A,
      //    then swapping provider override A -> B in implicit mode rebinds.
      await tester.pumpWidget(
        buildHost(
          target: resolved0,
          explicitFacade: null,
          providerFacade: libraryA,
        ),
      );
      expect(observedTitle, 'Facade A Work 0');

      await tester.pumpWidget(
        buildHost(
          target: resolved0,
          explicitFacade: null,
          providerFacade: libraryB,
        ),
      );
      expect(observedTitle, 'Facade B Work 0');

      // 3. Same explicit host widget type: target 0 -> target 1; old target
      //    updates do not affect target 1.
      await tester.pumpWidget(
        buildHost(
          target: resolved0,
          explicitFacade: libraryA,
          providerFacade: libraryA,
        ),
      );
      expect(observedTitle, 'Facade A Work 0');

      await tester.pumpWidget(
        buildHost(
          target: resolved1,
          explicitFacade: libraryA,
          providerFacade: libraryA,
        ),
      );
      expect(observedTitle, 'Facade A Work 1');
      libraryA.updatePlaybackHistory(
        trackPath: track0Path,
        position: const Duration(seconds: 5),
        now: DateTime.utc(2026, 12, 28, 10),
        updatePlayedAt: true,
      );
      await tester.pump();
      expect(observedPlayedAtMs, isNull);

      // 4. Duplicate callback independent cancel, throwing callback isolation,
      //    and re-entrant unsubscribe during full publish.
      final hits = <String>[];
      void sharedCallback(LibraryWorkRecord? _) => hits.add('shared');
      final cancelFirst = libraryA.listenPreparedWork(
        resolved0,
        sharedCallback,
      );
      final cancelSecond = libraryA.listenPreparedWork(
        resolved0,
        sharedCallback,
      );
      late final void Function() cancelSelf;
      cancelSelf = libraryA.listenPreparedWork(resolved0, (_) {
        hits.add('self-cancel');
        cancelSelf();
      });
      final cancelThrowing = libraryA.listenPreparedWork(resolved1, (_) {
        hits.add('throw');
        throw StateError('listener boom');
      });
      final cancelAfterThrow = libraryA.listenPreparedWork(resolved1, (_) {
        hits.add('after-throw');
      });

      // Cancel only the first duplicate registration; second still receives.
      cancelFirst();
      libraryA.updatePlaybackHistory(
        trackPath: track0Path,
        position: const Duration(seconds: 8),
        now: DateTime.utc(2026, 12, 28, 11),
        updatePlayedAt: true,
      );
      expect(hits, ['shared', 'self-cancel']);

      // Throwing listener on target 1 must not abort subsequent listeners.
      hits.clear();
      libraryA.updatePlaybackHistory(
        trackPath: track1Path,
        position: const Duration(seconds: 9),
        now: DateTime.utc(2026, 12, 28, 11, 30),
        updatePlayedAt: true,
      );
      expect(hits, ['throw', 'after-throw']);

      // Re-entrant unsubscribe during real full publish (reset) must fire both
      // callbacks without ConcurrentModificationError and detach both cleanly.
      final fullHits = <String>[];
      late final void Function() cancelOnFullA;
      late final void Function() cancelOnFullB;
      cancelOnFullA = libraryA.listenPreparedWork(resolved0, (_) {
        fullHits.add('full-A');
        cancelOnFullA();
      });
      cancelOnFullB = libraryA.listenPreparedWork(resolved1, (_) {
        fullHits.add('full-B');
        cancelOnFullB();
      });
      cancelSecond();
      cancelThrowing();
      cancelAfterThrow();

      await tester.runAsync(libraryA.prepareForPersistedStateReset);
      expect(fullHits, unorderedEquals(['full-A', 'full-B']));
      fullHits.clear();
      await tester.runAsync(libraryA.prepareForPersistedStateReset);
      expect(fullHits, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
      await tester.runAsync(() async {
        await libraryA.dispose();
        await libraryB.dispose();
        await dbA.close();
        await dbB.close();
      });
    },
  );

  testWidgets(
    'LibrarySearchAllResults invalidates cache and ignores late results across LibraryFacade swaps',
    (tester) async {
      UiInteractionCoordinator.instance.resetForTest();
      SharedPreferences.setMockInitialValues({});
      late Database dbA;
      late Database dbB;
      late _GatedSearchWorkRepository storeA;
      late _GatedSearchWorkRepository storeB;
      late LibraryFacade libraryA;
      late LibraryFacade libraryB;
      final workA = LibraryWorkRecord(
        target: AudioDetailTarget.libraryRootFolder('C:/Library/Alpha Work'),
        sourceRoot: 'C:/Library',
        title: 'Alpha Work',
        trackCount: 1,
        durationMs: 1234,
        hasSubtitle: false,
        sourceFingerprint: 'v1',
        entries: const [
          LibraryWorkEntry(
            sourcePath: 'C:/Library/Alpha Work/01.mp3',
            relativePath: '01.mp3',
            parentPath: '',
            name: '01.mp3',
            kind: LibraryWorkEntryKind.audio,
            durationMs: 1234,
          ),
        ],
      );
      final workB = LibraryWorkRecord(
        target: AudioDetailTarget.libraryRootFolder('C:/Library/Beta Work'),
        sourceRoot: 'C:/Library',
        title: 'Beta Work',
        trackCount: 1,
        durationMs: 1234,
        hasSubtitle: false,
        sourceFingerprint: 'v1',
        entries: const [
          LibraryWorkEntry(
            sourcePath: 'C:/Library/Beta Work/01.mp3',
            relativePath: '01.mp3',
            parentPath: '',
            name: '01.mp3',
            kind: LibraryWorkEntryKind.audio,
            durationMs: 1234,
          ),
        ],
      );
      await tester.runAsync(() async {
        dbA = await SqliteDatabase.open(inMemoryDatabasePath);
        dbB = await SqliteDatabase.open(inMemoryDatabasePath);
        await AppDatabase.createSchemaForTest(dbA);
        await AppDatabase.createSchemaForTest(dbB);
        storeA = _GatedSearchWorkRepository(database: AppDatabase.test(dbA));
        storeB = _GatedSearchWorkRepository(database: AppDatabase.test(dbB));
        await storeA.upsertMany([
          AudioDetail.empty(workA.target).copyWith(workTitle: 'Alpha Work'),
        ]);
        await storeA.replaceWorkIndex([workA]);
        await storeB.upsertMany([
          AudioDetail.empty(workB.target).copyWith(workTitle: 'Beta Work'),
        ]);
        await storeB.replaceWorkIndex([workB]);
        final serviceA = LibraryService();
        final serviceB = LibraryService();
        libraryA = LibraryFacade.create(
          databaseRepository: storeA,
          workIndexStore: storeA,
          service: serviceA,
          jsonDocumentStore: TestJsonDocumentStore(),
          coverArtworkCacheService: CoverArtworkCacheService(
            libraryService: serviceA,
          ),
        );
        libraryB = LibraryFacade.create(
          databaseRepository: storeB,
          workIndexStore: storeB,
          service: serviceB,
          jsonDocumentStore: TestJsonDocumentStore(),
          coverArtworkCacheService: CoverArtworkCacheService(
            libraryService: serviceB,
          ),
        );
        await libraryA.loadPersistedState();
        serviceA.libraryDerivedGeneration++;
        await libraryB.loadPersistedState();
        serviceB.libraryDerivedGeneration++;
      });

      // Both facades share identical structure/detail/prepared revisions.
      expect(libraryA.structureRevision, libraryB.structureRevision);
      expect(
        libraryA.detailCacheService.revision,
        libraryB.detailCacheService.revision,
      );
      expect(
        libraryA.preparedWorkContentRevision,
        libraryB.preparedWorkContentRevision,
      );

      final fixture = AppRuntimeWidgetTestFixture();
      final scrollController = ScrollController();
      final sharedSearchIndex = LibrarySearchIndex();
      addTearDown(() {
        scrollController.dispose();
        sharedSearchIndex.dispose();
      });

      Widget buildSearch(LibraryFacade facade, {String query = 'Work'}) =>
          fixture.build(
            Scaffold(
              body: LibrarySearchAllResults(
                query: query,
                structureRevision: facade.structureRevision,
                detailRevision: facade.detailCacheService.revision,
                scrollController: scrollController,
                topPadding: 0,
                isSelectionMode: false,
                selectedPaths: const {},
                onEnterSelectionMode: (_) {},
                onToggleSelection: (_) {},
                onTreeChanged: (_) {},
                searchIndex: sharedSearchIndex,
              ),
            ),
            overrides: [libraryFacadeProvider.overrideWithValue(facade)],
          );

      Future<void> pumpUntilText(String text) async {
        final finder = find.text(text, findRichText: true);
        for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(finder, findsOneWidget);
      }

      // 1. Same revisions & query: swapping A -> B must not reuse A's cached
      //    nodes or shared LibrarySearchIndex entry.
      await tester.pumpWidget(buildSearch(libraryA));
      await pumpUntilText('Alpha Work');
      expect(find.text('Beta Work', findRichText: true), findsNothing);

      await tester.pumpWidget(buildSearch(libraryB));
      await pumpUntilText('Beta Work');
      expect(find.text('Alpha Work', findRichText: true), findsNothing);

      // 2. Late async result from A for the exact same query and revisions
      //    must be discarded after switching to B.
      final freshSearchIndex = LibrarySearchIndex();
      addTearDown(freshSearchIndex.dispose);
      final enteredA = Completer<void>();
      final gateA = Completer<void>();
      final finishedA = Completer<void>();
      storeA
        ..onSearchEntered = () {
          if (!enteredA.isCompleted) enteredA.complete();
        }
        ..searchGate = gateA.future
        ..onSearchFinished = () {
          if (!finishedA.isCompleted) finishedA.complete();
        };

      final publishedTrees = <List<LibraryNode>>[];
      Widget buildIsolatedSearch(LibraryFacade facade) => fixture.build(
        Scaffold(
          body: LibrarySearchAllResults(
            query: 'Work',
            structureRevision: facade.structureRevision,
            detailRevision: facade.detailCacheService.revision,
            scrollController: scrollController,
            topPadding: 0,
            isSelectionMode: false,
            selectedPaths: const {},
            onEnterSelectionMode: (_) {},
            onToggleSelection: (_) {},
            onTreeChanged: publishedTrees.add,
            searchIndex: freshSearchIndex,
          ),
        ),
        overrides: [libraryFacadeProvider.overrideWithValue(facade)],
      );

      await tester.pumpWidget(buildIsolatedSearch(libraryA));
      await tester.runAsync(() => enteredA.future);
      expect(enteredA.isCompleted, isTrue);

      await tester.pumpWidget(buildIsolatedSearch(libraryB));
      await pumpUntilText('Beta Work');
      final commitsAfterB = publishedTrees.length;
      expect(commitsAfterB, greaterThan(0));
      expect(publishedTrees.last.map((node) => node.name), ['Beta Work']);

      gateA.complete();
      await tester.runAsync(() => finishedA.future);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(publishedTrees.length, commitsAfterB);
      expect(find.text('Beta Work', findRichText: true), findsOneWidget);
      expect(find.text('Alpha Work', findRichText: true), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
      await tester.runAsync(() async {
        await libraryA.dispose();
        await libraryB.dispose();
        await dbA.close();
        await dbB.close();
      });
    },
  );
}

class _GatedSearchWorkRepository extends SqliteLibraryRepository {
  _GatedSearchWorkRepository({required super.database});

  Future<void>? searchGate;
  VoidCallback? onSearchEntered;
  VoidCallback? onSearchFinished;

  @override
  Future<Set<AudioDetailTarget>?> searchWorkTargets({
    required List<String> requiredTerms,
    required List<String> optionalTerms,
  }) async {
    onSearchEntered?.call();
    final gate = searchGate;
    if (gate != null) {
      await gate;
    }
    try {
      return await super.searchWorkTargets(
        requiredTerms: requiredTerms,
        optionalTerms: optionalTerms,
      );
    } finally {
      onSearchFinished?.call();
    }
  }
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
