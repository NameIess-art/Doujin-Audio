import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/media/search_query_utils.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/app_search_suggestions.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/search_highlight.dart';
import 'package:doujin_audio/features/library/presentation/library_search_all_results.dart';
import 'package:doujin_audio/features/library/presentation/library_search_page.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_empty_scan.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_tree_widgets.dart';
import 'package:doujin_audio/features/library/presentation/library_view_models.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/runtime_test_models.dart';

class _ReadCountingTrackNode extends TrackNode {
  _ReadCountingTrackNode(super.track);

  int reads = 0;

  @override
  MusicTrack get track {
    reads++;
    return super.track;
  }
}

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);
  setUp(UiInteractionCoordinator.instance.resetForTest);
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  test('cold dispatch and counts never materialize nested track lists', () {
    final node = _ReadCountingTrackNode(
      testMusicTrack(
        name: 'Rain',
        path: '/work/rain.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      ),
    );
    final folder = FolderNode('Inner', '/work/inner')
      ..addChildren(List.filled(59, node));
    final root = FolderNode('Work', '/work')..addChild(folder);
    expect(useBackgroundLibrarySearch([folder]), isFalse);
    expect(useBackgroundLibrarySearch([root]), isTrue);
    expect(root.totalTrackCount, 59);
    folder.addChild(node);
    expect(root.totalTrackCount, 60);
    expect(node.reads, 0);
  });

  test(
    'work metadata and subtitle filters narrow keyword matches independently',
    () async {
      final matching = testMusicTrack(
        name: 'Rain',
        path: '/work/rain.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      );
      final sibling = testMusicTrack(
        name: 'Credits',
        path: '/work/credits.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      );
      final root = FolderNode('Work', '/work')
        ..addChild(TrackNode(matching))
        ..addChild(TrackNode(sibling));
      final target = AudioDetailTarget.libraryRootFolder(root.path);
      final date = DateTime(2024, 8, 12);
      final snapshot = AudioLibraryCategorySnapshot(
        entries: [
          AudioLibraryCategoryEntry(
            title: root.name,
            path: root.path,
            isFolder: true,
            target: target,
            detail: AudioDetail(
              target: target,
              rjCode: '',
              workTitle: 'Work',
              circleName: '',
              voiceActors: const [],
              tags: const [],
              rating: 4.5,
              releaseDate: date,
              duration: const Duration(minutes: 40),
            ),
            tracks: [matching, sibling],
          ),
        ],
        structureRevision: 1,
        detailRevision: 1,
      );
      final index = LibrarySearchIndex();
      addTearDown(index.dispose);
      final SearchFilters filters = (
        hasSubtitle: true,
        minimumRating: 4.5,
        minimumUserRating: null,
        listenStatus: null,
        minimumDuration: null,
        maximumDuration: const Duration(minutes: 40),
        firstReleaseDate: date,
        lastReleaseDate: null,
      );
      final result = await index.searchInBackground(
        query: 'Rain',
        tree: [root],
        structureRevision: 1,
        detailRevision: 1,
        categorySnapshot: snapshot,
        filters: filters,
      );
      expect(result.matchCount, 1);
      final indexed = AudioLibraryCategorySnapshot(
        entries: [
          AudioLibraryCategoryEntry(
            title: root.name,
            path: root.path,
            isFolder: true,
            target: target,
            detail: snapshot.entries.single.detail,
            indexedHasSubtitle: false,
            tracks: [matching],
          ),
        ],
        structureRevision: 2,
        detailRevision: 1,
      );
      final excluded = await index.searchInBackground(
        query: 'Rain',
        tree: [root],
        structureRevision: 2,
        detailRevision: 1,
        categorySnapshot: indexed,
        filters: filters,
      );
      expect(excluded.matchCount, 0);
      expect(excluded.initialRows, isEmpty);
      final imported = await index.searchInBackground(
        query: 'Rain',
        tree: [root],
        structureRevision: 2,
        detailRevision: 1,
        categorySnapshot: indexed,
        filters: filters,
        customSubtitleTargets: {target},
      );
      expect(imported.matchCount, 1);
      expect(
        index.resolve(
          query: 'Rain',
          tree: [root],
          structureRevision: 2,
          categorySnapshot: indexed,
          filters: filters,
          customSubtitleTargets: {target},
        ).matchCount,
        1,
      );
      expect(
        (result.tree.single as FolderNode).children.single.path,
        matching.path,
      );
      final withSubtitle = await result.filterSubtitles(
        snapshot: snapshot,
        hasSubtitle: true,
        checkTracks: (paths) async =>
            paths.where((p) => p == sibling.path).toSet(),
        isActive: () => true,
      );
      expect(withSubtitle, same(result));
      final withoutSubtitle = await result.filterSubtitles(
        snapshot: snapshot,
        hasSubtitle: false,
        checkTracks: (paths) async =>
            paths.where((p) => p == sibling.path).toSet(),
        isActive: () => true,
      );
      expect(withoutSubtitle?.tree, isEmpty);
      expect(withoutSubtitle?.expandedFolderPaths, isEmpty);
    },
  );

  test('search result cache invalidates structure and detail revisions', () {
    final index = LibrarySearchIndex();
    final result = FilteredLibraryTreeResult(tree: const [], matchCount: 0);
    index.storeResult(
      query: 'Ocean',
      structureRevision: 1,
      detailRevision: 2,
      result: result,
    );
    expect(
      index.cachedResult(
        query: 'Ocean',
        structureRevision: 1,
        detailRevision: 2,
      ),
      same(result),
    );
    expect(
      index.cachedResult(
        query: 'Ocean',
        structureRevision: 1,
        detailRevision: 3,
      ),
      isNull,
    );
    index.storeResult(
      query: 'Ocean',
      structureRevision: 1,
      detailRevision: 3,
      result: result,
    );
    expect(
      index.cachedResult(
        query: 'Ocean',
        structureRevision: 2,
        detailRevision: 3,
      ),
      isNull,
    );
  });

  test(
    'an invalidated subtitle lookup cannot repopulate search caches',
    () async {
      final track = testMusicTrack(
        name: 'Rain',
        path: '/work/rain.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      );
      final root = FolderNode('Work', '/work')..addChild(TrackNode(track));
      final result = FilteredLibraryTreeResult(tree: [root], matchCount: 1);
      final snapshot = AudioLibraryCategorySnapshot(
        entries: const [],
        structureRevision: 1,
        detailRevision: 1,
      );
      final index = LibrarySearchIndex();
      addTearDown(index.dispose);
      final lookupStarted = Completer<void>();
      final oldLookup = Completer<Set<String>>();
      var oldRequestIsActive = true;
      final old = result.filterSubtitles(
        snapshot: snapshot,
        hasSubtitle: true,
        checkTracks: (_) {
          lookupStarted.complete();
          return oldLookup.future;
        },
        isActive: () => oldRequestIsActive,
        trackSubtitleCache: index.trackSubtitleCacheForRevision(1),
        workSubtitleCache: index.workSubtitleCacheForRevision(1),
      );
      await lookupStarted.future;
      oldRequestIsActive = false;
      index.invalidateSubtitleCache();
      oldLookup.complete({track.path});
      expect(await old, isNull);

      final refreshed = await result.filterSubtitles(
        snapshot: snapshot,
        hasSubtitle: true,
        checkTracks: (_) async => const {},
        isActive: () => true,
        trackSubtitleCache: index.trackSubtitleCacheForRevision(1),
        workSubtitleCache: index.workSubtitleCacheForRevision(1),
      );
      expect(refreshed?.tree, isEmpty);
    },
  );

  test('search result cache retains only twelve recently used queries', () {
    final index = LibrarySearchIndex();
    final result = FilteredLibraryTreeResult(tree: const [], matchCount: 0);
    void store(int query) => index.storeResult(
      query: '$query',
      structureRevision: 1,
      detailRevision: 1,
      result: result,
    );
    FilteredLibraryTreeResult? cached(int query) => index.cachedResult(
      query: '$query',
      structureRevision: 1,
      detailRevision: 1,
    );
    for (var i = 0; i < 12; i++) {
      store(i);
    }
    expect(cached(0), same(result));
    store(12);
    expect(cached(1), isNull);
    expect(cached(0), same(result));
    expect(cached(12), same(result));
  });

  test('search reuses normalized text and keeps source folder links', () {
    final matchingTrack = _ReadCountingTrackNode(
      testMusicTrack(
        name: 'Ocean',
        path: '/library/track.mp3',
        groupKey: '/library/ocean',
        groupTitle: 'Ocean',
      ),
    );
    final matchingFolder = FolderNode('Ocean', '/library/ocean')
      ..addChild(matchingTrack);
    final root = FolderNode('Collection', '/library')..addChild(matchingFolder);
    final tree = <LibraryNode>[root];
    expect(root.totalTrackCount, 1);
    final index = LibrarySearchIndex();
    final ocean = index.resolve(
      tree: tree,
      query: 'Ocean',
      structureRevision: 1,
    );
    expect(ocean.matchCount, 1);
    final next = index.resolve(
      tree: tree,
      query: 'track',
      structureRevision: 1,
    );
    expect(next.matchCount, 1);
    final reads = matchingTrack.reads;
    expect(
      index.resolve(tree: tree, query: 'mp3', structureRevision: 1).matchCount,
      1,
    );
    expect(matchingTrack.reads, reads);
    matchingFolder.addChild(
      TrackNode(
        testMusicTrack(
          name: 'Next',
          path: '/library/next.mp3',
          groupKey: '/library/ocean',
          groupTitle: 'Ocean',
        ),
      ),
    );
    expect(root.totalTrackCount, 2);
  });

  test('background searches reuse a corpus across different queries', () async {
    final tracks = List<LibraryNode>.generate(
      250,
      (i) => TrackNode(
        testMusicTrack(
          name: 'Track $i',
          path: '/library/$i.mp3',
          groupKey: '/library/$i.mp3',
          groupTitle: 'Collection',
        ),
      ),
    );
    final folder = FolderNode('Collection', '/collection')..addChildren(tracks);
    final tree = <LibraryNode>[folder];
    final snapshot = AudioLibraryCategorySnapshot(
      entries: const [],
      structureRevision: 1,
      detailRevision: 0,
    );
    final index = LibrarySearchIndex();
    addTearDown(index.dispose);
    for (final id in [247, 248]) {
      final result = await index.searchInBackground(
        tree: tree,
        query: 'Track $id',
        structureRevision: 1,
        detailRevision: 0,
        categorySnapshot: snapshot,
      );
      expect(result.matchCount, 1);
      expect(result.expandedFolderPaths, {PathMatcher.normalize(folder.path)});
      expect(result.initialRows.last.node, same(tracks[id]));
    }
    final fullFolder = await index.searchInBackground(
      tree: tree,
      query: 'Collection',
      structureRevision: 1,
      detailRevision: 0,
      categorySnapshot: snapshot,
    );
    expect(fullFolder.initialRows.single.node, same(folder));

    final previous = index.searchInBackground(
      tree: tree,
      query: 'Track 247',
      structureRevision: 1,
      detailRevision: 0,
      categorySnapshot: snapshot,
    );
    final canceled = expectLater(previous, throwsStateError);
    final updated = await index.searchInBackground(
      tree: [tracks.last],
      query: 'Track 249',
      structureRevision: 2,
      detailRevision: 0,
      categorySnapshot: snapshot,
    );
    await canceled;
    expect(updated.initialRows.single.node, same(tracks.last));
  });

  Widget results({
    required AppRuntimeWidgetTestFixture fixture,
    required ScrollController scrollController,
    required String query,
    required ValueChanged<List<LibraryNode>> onTreeChanged,
    int queryRevision = 0,
  }) => LibrarySearchAllResults(
    query: query,
    queryRevision: queryRevision,
    structureRevision: fixture.library.structureRevision,
    detailRevision: fixture.library.detailCacheService.revision,
    scrollController: scrollController,
    topPadding: 0,
    isSelectionMode: false,
    selectedPaths: const {},
    onEnterSelectionMode: (_) {},
    onToggleSelection: (_) {},
    onTreeChanged: onTreeChanged,
  );

  testWidgets(
    'returning to a prior search reuses its result until the library changes',
    (tester) async {
      final tracks = [
        for (final name in ['Ocean', 'Rain'])
          testMusicTrack(
            name: '$name audio',
            path: '/library/$name.mp3',
            groupKey: '/library/$name.mp3',
            groupTitle: '$name audio',
            isSingle: true,
          ),
      ];
      final fixture = AppRuntimeWidgetTestFixture(
        libraryTreeSnapshotBuilder: (payload) async => LibraryTreeSnapshot(
          tree: payload.tracks.map(TrackNode.new).toList(),
          leafFolderCount: 0,
        ),
      );
      addTearDown(fixture.dispose);
      fixture.library.addTracks(tracks, persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await tester.runAsync(
        fixture.library.coverArtworkCacheService.initialize,
      );
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final query = ValueNotifier((query: 'Ocean', revision: 0));
      addTearDown(query.dispose);
      List<LibraryNode> published = const [];
      await tester.pumpWidget(
        fixture.build(
          ValueListenableBuilder<({String query, int revision})>(
            valueListenable: query,
            builder: (_, value, _) => results(
              fixture: fixture,
              scrollController: controller,
              query: value.query,
              queryRevision: value.revision,
              onTreeChanged: (tree) => published = tree,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final firstResult = published;
      expect(firstResult.single.path, tracks.first.path);
      query.value = (query: 'Rain', revision: 1);
      await tester.pumpAndSettle();
      expect(published.single.path, tracks.last.path);
      query.value = (query: 'Ocean', revision: 2);
      await tester.pumpAndSettle();
      expect(published, same(firstResult));

      fixture.library.addTracks([
        testMusicTrack(
          name: 'Ocean added',
          path: '/library/added.mp3',
          groupKey: '/library/added.mp3',
          groupTitle: 'Ocean added',
          isSingle: true,
        ),
      ], persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      query.value = (query: 'Ocean', revision: 3);
      await tester.pumpAndSettle();
      expect(published, isNot(same(firstResult)));
      expect(published, hasLength(2));
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('empty query starts no search and displays no works', (
    tester,
  ) async {
    var builds = 0;
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) async {
        builds++;
        return LibraryTreeSnapshot(tree: const [], leafFolderCount: 0);
      },
    );
    addTearDown(fixture.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      fixture.build(
        results(
          fixture: fixture,
          scrollController: controller,
          query: '',
          onTreeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LibraryTreeItem), findsNothing);
    expect(find.byType(LibraryLoadingSkeleton), findsNothing);
    expect(builds, 0);
  });

  testWidgets(
    'reopening search shows suggestions until a new confirmation',
    (tester) async {
      var builds = 0;
      final tracks = List.generate(
        40,
        (index) => testMusicTrack(
          name: 'Warm audio $index',
          path: '/library/$index.mp3',
          groupKey: '/library/$index.mp3',
          groupTitle: 'Warm audio $index',
          isSingle: true,
        ),
      );
      final fixture = AppRuntimeWidgetTestFixture(
        libraryTreeSnapshotBuilder: (_) async {
          builds++;
          return LibraryTreeSnapshot(
            tree: tracks.map(TrackNode.new).toList(),
            leafFolderCount: 0,
          );
        },
      );
      addTearDown(fixture.dispose);
      fixture.library.addTracks(tracks, persist: false);
      await tester.runAsync(
        () => fixture.library.detailCacheService.loadMany(
          tracks.map((track) => AudioDetailTarget.singleAudioFile(track.path)),
        ),
      );
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await fixture.library.loadLibraryTree();
      await tester.pumpWidget(
        fixture.build(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  buildAppPageRoute<void>(
                    context: context,
                    duration: Duration.zero,
                    child: const LibrarySearchPage(),
                  ),
                ),
                child: const Text('Open search'),
              ),
            ),
          ),
        ),
      );
      Future<void> openAndConfirm() async {
        await tester.tap(find.text('Open search'));
        await tester.pumpAndSettle();
        expect(find.byType(LibraryTreeItem), findsNothing);
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const ValueKey('app_search_field')),
          'Warm',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('Warm audio 0', findRichText: true), findsWidgets);
        final list = tester.widget<ListView>(
          find.byKey(const ValueKey('library_search_results_all')),
        );
        expect(list.controller!.offset, 0);
      }

      await openAndConfirm();
      await tester.drag(
        find.byKey(const ValueKey('library_search_results_all')),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListView>(
              find.byKey(const ValueKey('library_search_results_all')),
            )
            .controller!
            .offset,
        greaterThan(0),
      );
      Navigator.of(tester.element(find.byType(LibrarySearchPage))).pop();
      await tester.pumpAndSettle();
      await openAndConfirm();
      expect(builds, 1);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'pending searches retain old highlights but disable old result actions',
    (tester) async {
      final pending = Completer<LibraryTreeSnapshot>();
      final tracks = [
        for (final name in ['Ocean', 'Rain'])
          testMusicTrack(
            name: '$name audio',
            path: '/library/$name.mp3',
            groupKey: '/library/$name.mp3',
            groupTitle: '$name audio',
            isSingle: true,
          ),
      ];
      final nodes = tracks.map(TrackNode.new).toList();
      var builds = 0;
      final fixture = AppRuntimeWidgetTestFixture(
        libraryTreeSnapshotBuilder: (_) => ++builds == 1
            ? Future.value(LibraryTreeSnapshot(tree: nodes, leafFolderCount: 0))
            : pending.future,
      );
      addTearDown(fixture.dispose);
      fixture.library.addTracks(tracks, persist: false);
      fixture.library.snapshotCacheService.adoptCardSnapshot(
        LibraryTreeSnapshot(tree: nodes, leafFolderCount: 0),
      );
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await tester.runAsync(
        fixture.library.coverArtworkCacheService.initialize,
      );
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final query = ValueNotifier((query: 'audio', revision: 0));
      addTearDown(query.dispose);
      List<LibraryNode> selectionTree = const [];
      await tester.pumpWidget(
        fixture.build(
          ValueListenableBuilder<({String query, int revision})>(
            valueListenable: query,
            builder: (_, value, _) => results(
              fixture: fixture,
              scrollController: controller,
              query: value.query,
              queryRevision: value.revision,
              onTreeChanged: (tree) => selectionTree = tree,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final listFinder = find.byKey(
        const ValueKey('library_search_results_all'),
      );
      final initialList = tester.element(listFinder);
      final initialRow = tester.element(
        find.byKey(const ValueKey('search_/library/Ocean.mp3')),
      );
      fixture.library.addTracks([
        testMusicTrack(
          name: 'Other',
          path: '/other.mp3',
          groupKey: '/other.mp3',
          groupTitle: 'Other',
          isSingle: true,
        ),
      ], persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      query.value = (query: 'Ocean', revision: 1);
      selectionTree = const [];
      await tester.pump();
      expect(find.byType(LibraryLoadingSkeleton), findsNothing);
      expect(tester.element(listFinder), same(initialList));
      expect(
        tester.element(find.byKey(const ValueKey('search_/library/Ocean.mp3'))),
        same(initialRow),
      );
      expect(SearchHighlightScope.termsOf(tester.element(listFinder)), [
        'audio',
      ]);
      expect(selectionTree, isEmpty);
      expect(
        find.text('Ocean audio', findRichText: true).hitTestable(),
        findsNothing,
      );

      pending.complete(LibraryTreeSnapshot(tree: nodes, leafFolderCount: 0));
      await tester.pumpAndSettle();
      expect(find.text('Ocean audio', findRichText: true), findsWidgets);
      expect(
        find.text('Ocean audio', findRichText: true).hitTestable(),
        findsWidgets,
      );
      expect(find.text('Rain audio', findRichText: true), findsNothing);
      expect(selectionTree.single.path, tracks.first.path);
      expect(tester.element(listFinder), same(initialList));
      expect(SearchHighlightScope.termsOf(tester.element(listFinder)), [
        'Ocean',
      ]);

      final interaction = Object();
      UiInteractionCoordinator.instance.beginInteraction(interaction);
      query.value = (query: 'Rain', revision: 2);
      await tester.pump();
      await tester.pump();
      expect(find.byType(LibraryLoadingSkeleton), findsNothing);
      expect(find.text('Ocean audio', findRichText: true), findsWidgets);
      expect(SearchHighlightScope.termsOf(tester.element(listFinder)), [
        'Ocean',
      ]);
      query.value = (query: 'Missing', revision: 3);
      await tester.pump();
      await tester.pump();
      query.value = (query: 'audio', revision: 4);
      await tester.pump();
      UiInteractionCoordinator.instance.cancelInteraction(interaction);
      await tester.pumpAndSettle();
      expect(find.byType(LibraryLoadingSkeleton), findsNothing);
      expect(find.text('Ocean audio', findRichText: true), findsWidgets);
      expect(find.text('Rain audio', findRichText: true), findsWidgets);
      expect(selectionTree, nodes);
      expect(tester.element(listFinder), same(initialList));
      expect(SearchHighlightScope.termsOf(tester.element(listFinder)), [
        'audio',
      ]);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('late earlier query cannot replace the latest result', (
    tester,
  ) async {
    final first = Completer<LibraryTreeSnapshot>();
    final second = Completer<LibraryTreeSnapshot>();
    var requests = 0;
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) =>
          ++requests == 1 ? first.future : second.future,
    );
    addTearDown(fixture.dispose);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final query = ValueNotifier((query: 'Earlier', revision: 0));
    addTearDown(query.dispose);
    final earlier = testMusicTrack(
      name: 'Earlier audio',
      path: '/library/earlier.mp3',
      groupKey: '/library/earlier.mp3',
      groupTitle: 'earlier',
      isSingle: true,
    );
    final latest = testMusicTrack(
      name: 'Latest audio',
      path: '/library/latest.mp3',
      groupKey: '/library/latest.mp3',
      groupTitle: 'latest',
      isSingle: true,
    );
    fixture.library.addTracks([earlier], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    final published = <List<LibraryNode>>[];
    await tester.pumpWidget(
      fixture.build(
        ValueListenableBuilder<({String query, int revision})>(
          valueListenable: query,
          builder: (_, value, _) => results(
            fixture: fixture,
            scrollController: scrollController,
            query: value.query,
            queryRevision: value.revision,
            onTreeChanged: published.add,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(requests, 1);

    fixture.library.addTracks([latest], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    query.value = (query: 'Latest', revision: 1);
    await tester.pump();
    await tester.pump();
    expect(requests, 2);

    second.complete(
      LibraryTreeSnapshot(tree: [TrackNode(latest)], leafFolderCount: 0),
    );
    await tester.pumpAndSettle();
    expect(published.last.single.path, latest.path);
    final commitCount = published.length;
    final oldNode = _ReadCountingTrackNode(earlier);
    first.complete(LibraryTreeSnapshot(tree: [oldNode], leafFolderCount: 0));
    await tester.pumpAndSettle();

    expect(published.length, commitCount);
    expect(oldNode.reads, 0);
    expect(find.text('Latest audio', findRichText: true), findsWidgets);
    expect(find.text('Earlier audio', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'resubmitting a failed confirmed query retries its previous error',
    (tester) async {
      var requests = 0;
      final track = testMusicTrack(
        name: 'Recovered audio',
        path: '/library/recovered.mp3',
        groupKey: '/library/recovered.mp3',
        groupTitle: 'Recovered audio',
        isSingle: true,
      );
      final fixture = AppRuntimeWidgetTestFixture(
        libraryTreeSnapshotBuilder: (_) async {
          if (++requests == 1) throw StateError('First card request failed');
          return LibraryTreeSnapshot(
            tree: [TrackNode(track)],
            leafFolderCount: 0,
          );
        },
      );
      addTearDown(fixture.dispose);
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final queryRevision = ValueNotifier(0);
      addTearDown(queryRevision.dispose);
      fixture.library.addTracks([track], persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await tester.runAsync(
        fixture.library.coverArtworkCacheService.initialize,
      );
      await tester.pumpWidget(
        fixture.build(
          ValueListenableBuilder<int>(
            valueListenable: queryRevision,
            builder: (_, revision, _) => results(
              fixture: fixture,
              scrollController: scrollController,
              query: 'Recovered',
              queryRevision: revision,
              onTreeChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library_search_error')),
        findsOneWidget,
      );

      queryRevision.value++;
      await tester.pumpAndSettle();

      expect(requests, 2);
      expect(find.byKey(const ValueKey('library_search_error')), findsNothing);
      expect(find.text('Recovered audio', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'library search can submit a duration without a keyword',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.library.addTracks([
        for (final (label, minutes) in [
          ('Short audio', 20),
          ('Long audio', 40),
        ])
          testMusicTrack(
            name: label,
            path: '/$label.mp3',
            groupKey: '/$label.mp3',
            groupTitle: label,
            isSingle: true,
          ).copyWith(duration: Duration(minutes: minutes)),
      ], persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await tester.runAsync(fixture.library.loadLibraryTree);
      await tester.pumpWidget(fixture.build(const LibrarySearchPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search_other_filters')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search_minimum_duration')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '30');
      await tester.tap(
        find.descendant(
          of: find.byType(AppEditPanelForm),
          matching: find.text(fixture.languageProvider.tr('confirm')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app_search_confirm')));
      await pumpUntilFound(tester, find.text('Long audio'));
      expect(find.text('Short audio'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(LibrarySearchAllResults),
          matching: find.byType(InputChip),
        ),
        findsNothing,
      );
      expect(fixture.settings.slice.state.librarySearchHistory, isEmpty);
    },
    variant: kBothPlatforms,
  );

  testWidgets('editing a confirmed page cancels its pending result', (
    tester,
  ) async {
    final pending = Completer<LibraryTreeSnapshot>();
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) => pending.future,
    );
    addTearDown(fixture.dispose);
    final track = testMusicTrack(
      name: 'Pending audio',
      path: '/pending.mp3',
      groupKey: '/pending.mp3',
      groupTitle: 'Pending audio',
      isSingle: true,
    );
    fixture.library.addTracks([track], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    await tester.pumpWidget(fixture.build(const LibrarySearchPage()));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('app_search_field'));
    await tester.enterText(field, 'Pending');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.byType(LibrarySearchAllResults), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
    await tester.pump();
    await tester.enterText(field, 'Other');
    await tester.pumpAndSettle();
    final node = _ReadCountingTrackNode(track);
    pending.complete(LibraryTreeSnapshot(tree: [node], leafFolderCount: 0));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('library_search_suggestions')),
      findsOneWidget,
    );
    expect(find.byType(LibrarySearchAllResults), findsNothing);
    expect(find.byType(LibraryTreeItem), findsNothing);
    expect(node.reads, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposed results ignore a pending tree and publish no result', (
    tester,
  ) async {
    final pending = Completer<LibraryTreeSnapshot>();
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) => pending.future,
    );
    addTearDown(fixture.dispose);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final track = testMusicTrack(
      name: 'Pending audio',
      path: '/library/pending.mp3',
      groupKey: '/library/pending.mp3',
      groupTitle: 'pending',
      isSingle: true,
    );
    fixture.library.addTracks([track], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    final published = <List<LibraryNode>>[];
    await tester.pumpWidget(
      fixture.build(
        results(
          fixture: fixture,
          scrollController: scrollController,
          query: 'Pending',
          onTreeChanged: published.add,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    final node = _ReadCountingTrackNode(track);
    pending.complete(LibraryTreeSnapshot(tree: [node], leafFolderCount: 0));
    await tester.pumpAndSettle();

    expect(published, isEmpty);
    expect(node.reads, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search shows matching audio without folder expand buttons', (
    tester,
  ) async {
    final track = testMusicTrack(
      name: 'Nested audio',
      path: '/library/work/chapter/nested.mp3',
      groupKey: '/library/work',
      groupTitle: 'Work',
    );
    final chapter = FolderNode('Chapter', '/library/work/chapter', depth: 1)
      ..addChildren([TrackNode(track)]);
    final folder = FolderNode('Work', '/library/work')..addChildren([chapter]);
    var requests = 0;
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) async {
        requests++;
        return LibraryTreeSnapshot(tree: [folder], leafFolderCount: 1);
      },
    );
    addTearDown(fixture.dispose);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    fixture.library.addTracks([track], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    await fixture.library.loadLibraryTree();
    await tester.pumpWidget(
      fixture.build(
        results(
          fixture: fixture,
          scrollController: scrollController,
          query: 'Work',
          onTreeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nested audio', findRichText: true), findsNothing);
    final expansionIcons = find.descendant(
      of: find.byKey(const ValueKey('library_search_results_all')),
      matching: find.byIcon(Icons.expand_more_rounded),
    );
    expect(expansionIcons, findsNothing);
    await tester.pumpWidget(
      fixture.build(
        results(
          fixture: fixture,
          scrollController: scrollController,
          query: 'Nested',
          onTreeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nested audio', findRichText: true), findsOneWidget);
    final rootToggle = find.byKey(
      ValueKey<String>(
        'search_folder_expand_toggle_${PathMatcher.normalize('/library/work')}',
      ),
    );
    expect(rootToggle, findsOneWidget);
    await tester.tap(rootToggle);
    await tester.pumpAndSettle();
    expect(find.text('Nested audio', findRichText: true), findsNothing);
    await tester.tap(rootToggle);
    await tester.pumpAndSettle();
    expect(find.text('Nested audio', findRichText: true), findsOneWidget);
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'empty search results show clear filters and edit search recovery CTAs',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      await fixture.library.loadLibraryTree();

      var clearedFilters = 0;
      var editedSearch = 0;

      await tester.pumpWidget(
        fixture.build(
          LibrarySearchAllResults(
            query: 'no-such-work',
            filters: const (
              hasSubtitle: null,
              minimumRating: 4.5,
              minimumUserRating: null,
              listenStatus: null,
              minimumDuration: null,
              maximumDuration: null,
              firstReleaseDate: null,
              lastReleaseDate: null,
            ),
            structureRevision: fixture.library.structureRevision,
            detailRevision: fixture.library.detailCacheService.revision,
            scrollController: scrollController,
            topPadding: 0,
            isSelectionMode: false,
            selectedPaths: const {},
            onEnterSelectionMode: (_) {},
            onToggleSelection: (_) {},
            onTreeChanged: (_) {},
            onClearFilters: () => clearedFilters++,
            onEditSearch: () => editedSearch++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('library_search_clear_filters_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('library_search_edit_search_button')),
      );
      await tester.pump();

      expect(clearedFilters, 1);
      expect(editedSearch, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'IME composing collapse updates suggestion chip selection without new text changes',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final target = AudioDetailTarget.libraryRootFolder('/library/work');
      fixture.library.addWatchedFolder('/library/work', notify: false);
      fixture.library.addTracks([
        testMusicTrack(
          name: 'Track',
          path: '/library/work/01.mp3',
          groupKey: '/library/work',
          groupTitle: 'Work',
        ),
      ], persist: false);
      await tester.runAsync(
        () => fixture.library.saveAudioDetail(
          AudioDetail.empty(target).copyWith(tags: const ['ASMR']),
        ),
      );
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);

      await tester.pumpWidget(fixture.build(const LibrarySearchPage()));
      await tester.pumpAndSettle();

      final textField = tester.widget<TextField>(
        find.byKey(const ValueKey('app_search_field')),
      );
      final controller = textField.controller!;

      AppSearchSuggestionSection tagSection() =>
          tester.widget(find.byKey(const ValueKey('library_search_tags')));

      // Simulate IME composing text 'ASMR': onChanged parses it, but selection
      // sync defers while composing is active.
      controller.value = const TextEditingValue(
        text: 'ASMR',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      );
      textField.onChanged?.call('ASMR');
      await tester.pump();
      expect(tagSection().isSelected('ASMR'), isFalse);

      // Collapse composing range without changing text: controller listener
      // must flush suggestion chip selection.
      controller.value = const TextEditingValue(
        text: 'ASMR',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();
      expect(tagSection().isSelected('ASMR'), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
