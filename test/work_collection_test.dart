import 'dart:async';

import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/core/widgets/animated_reorder.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/selection_checkmark.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_ui_helpers.dart';
import 'package:doujin_audio/features/work_collection/application/collection_controller.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_store.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_actions.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_page.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_tile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/test_collection_store.dart';

class _DelayedCollectionSubtitles extends PlaybackSubtitleService {
  _DelayedCollectionSubtitles() : super(trackResolver: (_) => null);

  final paths = Completer<List<String>>();
  int probes = 0;

  @override
  Future<List<String>> localTracksWithCustomSubtitles() {
    probes++;
    return paths.future;
  }
}

void main() {
  final first = CollectionWork.local(
    AudioDetailTarget.libraryRootFolder(r'C:\示例\作品 1'),
    title: 'Sleep',
    code: 'RJ123456',
  );
  final remote = CollectionWork.online(
    AsmrWork.fromJson(const {
      'id': 123456,
      'title': 'Online',
      'sourceId': 'RJ123456',
      'sourceType': 'DLsite',
    }),
  );

  test('reload skips corrupt groups and items without losing valid rows', () async {
    final store = TestCollectionStore();
    addTearDown(store.dispose);
    final item = {...first.toItem(), 'group': 'g', 'created': '2'};
    await store.write([
      const CollectionRow(kind: 'group', id: 'g', data: {'name': 'OK', 'created': '1'}),
      const CollectionRow(kind: 'group', id: 'a', data: {'created': '1'}),
      const CollectionRow(kind: 'group', id: 'b', data: {'name': 'Bad', 'created': 'x'}),
      for (final key in ['group', 'work', 'created', 'title'])
        CollectionRow(kind: 'item', id: key, data: {...item}..remove(key)),
      CollectionRow(kind: 'item', id: 'bad', data: {...item, 'created': 'x'}),
      CollectionRow(kind: 'item', id: 'good', data: item),
    ], []);
    final controller = CollectionController(store, catalog: () => [first]);
    addTearDown(controller.dispose);
    await controller.settled;
    expect(controller.error, isNull);
    expect(controller.groups.single.items.single.id, 'good');
    expect(controller.groups.single.updated, 2);
  });

  test(
    'a unique local RJ copy takes priority even when the LAN peer is connected',
    () async {
      final host = TestCollectionStore();
      final store = TestCollectionStore();
      addTearDown(host.dispose);
      addTearDown(store.dispose);
      final source = CollectionController(host, catalog: () => [first]);
      addTearDown(source.dispose);
      final id = await source.saveGroup('Group');
      await source.setMembership([first], {id: true});
      await store.write(
        host.rows.values.where((r) => r.kind != 'binding').toList(),
        [],
      );
      final local = <CollectionWork>[first];
      final peer = RemoteLibraryWork(
        sourceId: 'phone',
        workId: 'a',
        title: 'Phone',
        collectionId: source.identity(first),
        rjCode: first.code,
        circleName: '',
      );
      final connected = [peer];
      final controller = CollectionController(
        store,
        catalog: () => local,
        connectedWorks: () => connected,
      );
      addTearDown(controller.dispose);
      await controller.settled;
      CollectionWork item() => controller.group(id)!.items.single.work;
      expect(item().target, first.target);
      expect(item().isLocal, isTrue);
      expect(controller.contains(first), isTrue);
      connected.clear();
      controller.retry();
      await controller.settled;
      expect(item().target, first.target);
      expect(store.rows.values.any((r) => r.kind == 'binding'), isFalse);
      local.clear();
      connected.add(
        RemoteLibraryWork(
          sourceId: 'other',
          workId: 'b',
          title: 'Other',
          rjCode: first.code,
          circleName: '',
        ),
      );
      controller.retry();
      await controller.settled;
      expect(item().remoteOffline, isTrue);
      expect(item().available, isFalse);
      connected.add(peer);
      controller.retry();
      await controller.settled;
      expect(item().lan, same(peer));
    },
  );

  testWidgets(
    'online favorites follow catalog changes without losing their source',
    (tester) async {
      final store = TestCollectionStore();
      final changes = StreamController<int>.broadcast(sync: true);
      final catalog = <CollectionWork>[];
      final controller = CollectionController(
        store,
        catalog: () => catalog,
        catalogChanges: changes.stream,
      );
      addTearDown(store.dispose);
      addTearDown(changes.close);
      addTearDown(controller.dispose);
      final group = await controller.saveGroup('Original');
      final other = await controller.saveGroup('Other');
      await controller.setMembership([remote], {group: true});
      CollectionWork item(String id) => controller.group(id)!.items.single.work;
      expect(item(group).online?.id, remote.online!.id);

      catalog.add(first);
      changes.add(1);
      await tester.pump(const Duration(milliseconds: 300));
      await controller.settled;
      expect(item(group).target, first.target);
      expect(item(group).title, first.title);
      expect(item(group).id, remote.id);
      await controller.setMembership(
        [item(group)],
        {other: true, group: false},
      );
      expect(controller.group(group)!.items, isEmpty);
      expect(item(other).target, first.target);
      expect(store.rows.values.any((row) => row.kind == 'binding'), isFalse);

      catalog.clear();
      changes.add(2);
      await tester.pump(const Duration(milliseconds: 300));
      await controller.settled;
      expect(item(other).online?.id, remote.online!.id);
      expect(item(other).title, remote.title);
      expect(item(other).target, isNull);
    },
  );

  test('mixed membership and cross-device placeholder matching', () async {
    final store = TestCollectionStore();
    final c = CollectionController(store, catalog: () => [first]);
    addTearDown(store.dispose);
    addTearDown(c.dispose);
    await c.settled;
    final g = await c.saveGroup('Group');
    final other = await c.saveGroup('Other');
    await c.setMembership([first, first, remote], {g: true, other: true});
    expect(c.group(g)!.items, hasLength(2));
    expect(c.contains(first), isTrue);
    expect(c.contains(remote), isTrue);
    expect(c.group(g)!.items.first.work.id, remote.id);
    expect(c.group(g)!.items.first.work.target, first.target);
    expect(c.group(other)!.items.last.work.target, first.target);
    await c.setMembership([first], {g: false});
    expect(c.contains(first), isTrue);
    final portable = store.rows.values
        .where((r) => r.kind != 'binding')
        .toList();
    expect(
      portable.map((r) => r.data).join(),
      isNot(contains(first.target!.targetPath)),
    );
    final peer = TestCollectionStore();
    addTearDown(peer.dispose);
    await peer.write(portable, []);
    final another = CollectionWork.local(
      AudioDetailTarget.libraryRootFolder('/手机/作品'),
      title: 'Other path',
      code: first.code,
    );
    var library = [another, first];
    final synced = CollectionController(peer, catalog: () => library);
    addTearDown(synced.dispose);
    await synced.settled;
    expect(
      synced
          .group(other)!
          .items
          .singleWhere((item) => item.work.isRemote)
          .work
          .available,
      isFalse,
    );
    library = [another];
    synced.retry();
    await synced.settled;
    expect(synced.group(other)!.items.map((item) => item.work.target), [
      another.target,
      another.target,
    ]);
    expect(synced.contains(another), isTrue);
    await c.deleteGroup(other);
    expect(c.contains(first), isFalse);
    expect(c.contains(remote), isTrue);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('collection groups and fallback tiles on ${platform.name}', (
      tester,
    ) async {
      final desktop = platform == TargetPlatform.windows;
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(
        desktop ? const Size(960, 600) : const Size(360, 680),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = TestCollectionStore();
      final c = CollectionController(store, catalog: () => []);
      await c.settled;
      final id = await c.saveGroup('Sleep group');
      await c.setMembership([first, remote], {id: true});
      c.dispose();
      await store.write([], [
        for (final row in store.rows.values)
          if (row.kind == 'binding') (kind: 'binding', id: row.id),
      ]);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const CollectionPage(),
          overrides: [
            collectionStoreProvider.overrideWithValue(store),
            workLibraryDisplayModeProvider.overrideWithValue(
              desktop
                  ? WorkLibraryDisplayMode.grid
                  : WorkLibraryDisplayMode.list,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final state = ProviderScope.containerOf(
        tester.element(find.byType(CollectionPage)),
      ).read(collectionControllerProvider)!;
      expect(state.groups.single.items, hasLength(2));

      expect(find.byType(CollectionWorkTile), findsNothing);
      await tester.tapAt(
        tester.getCenter(find.byType(LibraryLikeWorkCardContent).first),
      );
      await tester.pumpAndSettle();
      final missing = find.byWidgetPredicate(
        (w) => w is CollectionWorkTile && !w.work.available,
      );
      expect(missing, findsOneWidget);
      expect(tester.widget<CollectionWorkTile>(missing).onTap, isNull);
      expect(tester.widget<CollectionWorkTile>(missing).onLongPress, isNotNull);
      expect(
        find.textContaining(
          fixture.languageProvider.tr('collection_remote_offline'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: missing,
          matching: find.byWidgetPredicate(
            (w) =>
                w is ColorFiltered &&
                w.colorFilter == unavailableCollectionWorkColorFilter,
          ),
        ),
        findsOneWidget,
      );
      expect(find.byType(CollectionWorkTile), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets(
    'partial group selection remains unchanged when another group is selected',
    (tester) async {
      final store = TestCollectionStore();
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      final c = CollectionController(store, catalog: () => [first]);
      await c.settled;
      final a = await c.saveGroup('Mixed');
      final b = await c.saveGroup('Second');
      await c.setMembership([first], {a: true});
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => chooseWorkGroups(context, ref, [first, remote]),
              child: const Text('choose'),
            ),
          ),
          overrides: [collectionControllerProvider.overrideWith((ref) => c)],
        ),
      );
      await tester.tap(find.text('choose'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byKey(ValueKey(a))).value,
        isNull,
      );
      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(fixture.languageProvider.tr('confirm')));
      await tester.pumpAndSettle();
      expect(c.group(a)!.items.length, 1);
      expect(c.group(b)!.items.length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'first collection requires explicit confirmation even after creating a group',
    (tester) async {
      final store = TestCollectionStore();
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      final c = CollectionController(store, catalog: () => [first]);
      await c.settled;
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => chooseWorkGroups(context, ref, [first]),
              child: const Text('choose'),
            ),
          ),
          overrides: [collectionControllerProvider.overrideWith((ref) => c)],
        ),
      );
      final tr = fixture.languageProvider.tr;
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await tap('choose');
      final desktop = defaultTargetPlatform == TargetPlatform.windows;
      final pickerRoute = ModalRoute.of(
        tester.element(find.text(tr('collection_choose'))),
      );
      await tester.tap(find.text(tr('collection_new')));
      await tester.pump();
      if (!desktop) expect(find.byType(TextField), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text(tr('collection_choose')), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      final editorRoute = ModalRoute.of(tester.element(find.byType(TextField)));
      if (desktop) {
        expect(editorRoute, same(pickerRoute));
      } else {
        expect(pickerRoute!.isActive, isFalse);
      }
      await tester.enterText(find.byType(TextField), 'First');
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('confirm')));
      await tester.pump();
      if (!desktop) expect(find.byType(BottomSheet), findsNothing);
      await tester.pumpAndSettle();
      expect(c.groups.single.name, 'First');
      expect(c.contains(first), isFalse);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      await tap(tr('confirm'));
      expect(c.contains(first), isTrue);
      await tap('choose');
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      await tap('First');
      await tap(tr('cancel'));
      expect(c.contains(first), isTrue);

      final original = c.groups.single.id;
      final other = await c.saveGroup('Second');
      Future<void> checkGroups(bool inFirst, bool inSecond) async {
        await tap('choose');
        for (final entry in {original: inFirst, other: inSecond}.entries) {
          expect(
            tester
                .widget<CheckboxListTile>(find.byKey(ValueKey(entry.key)))
                .value,
            entry.value,
          );
        }
      }

      await checkGroups(true, false);
      await tap('Second');
      await tap(tr('collection_new'));
      await tap(tr('cancel'));
      expect(
        tester.widget<CheckboxListTile>(find.byKey(ValueKey(other))).value,
        isTrue,
      );
      await tap(tr('confirm'));
      await checkGroups(true, true);
      await tap('First');
      await tap(tr('confirm'));
      await checkGroups(false, true);
      await tap('Second');
      await tap('First');
      await tap(tr('confirm'));
      await checkGroups(true, false);
      await tap('First');
      await tap(tr('confirm'));
      expect(c.contains(first), isFalse);
      expect(c.groups, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'collection groups and members keep both header rows fixed while scrolling',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = TestCollectionStore();
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      final works = List.generate(
        14,
        (i) => CollectionWork.local(
          AudioDetailTarget.libraryRootFolder('/library/work$i'),
          title: 'Work $i',
        ),
      );
      final controller = CollectionController(store, catalog: () => works);
      await controller.settled;
      final groups = [
        for (var i = 0; i < 14; i++) await controller.saveGroup('Group $i'),
      ];
      await controller.setMembership(works, {
        for (final id in groups) id: true,
      });
      await tester.pumpWidget(
        fixture.build(
          const CollectionPage(),
          overrides: [
            collectionControllerProvider.overrideWith((ref) => controller),
            workLibraryDisplayModeProvider.overrideWithValue(
              WorkLibraryDisplayMode.list,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      Future<void> checkRows(String secondRowKey) async {
        final title = find.byType(HeaderTopCapsule);
        final second = find.byKey(ValueKey(secondRowKey));
        final titleRect = tester.getRect(title);
        final secondRect = tester.getRect(second);
        expect(secondRect.top, greaterThan(titleRect.bottom));
        final list = find.byType(CustomScrollView);
        await tester.drag(list, const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CustomScrollView>(list).controller!.offset,
          greaterThan(56),
        );
        expect(tester.getRect(title), titleRect);
        expect(tester.getRect(second), secondRect);
        expect(title.hitTestable(), findsOneWidget);
      }

      await checkRows('collection_group_sort_button');
      await tester.tap(find.byType(CollectionCardSurface).hitTestable().last);
      await tester.pumpAndSettle();
      await checkRows('collection_member_sort_button');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'collection page puts search capsule in header row 2, omits group buttons, matches library card metrics, and enters selection mode on long press',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const surfaceSize = Size(360, 680);
      await tester.binding.setSurfaceSize(surfaceSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = TestCollectionStore();
      final c = CollectionController(store, catalog: () => [first]);
      await c.settled;
      final groupId = await c.saveGroup('Pure');
      await c.setMembership([first, remote], {groupId: true});
      c.dispose();

      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const CollectionPage(),
          overrides: [
            collectionStoreProvider.overrideWithValue(store),
            workLibraryDisplayModeProvider.overrideWithValue(
              WorkLibraryDisplayMode.list,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Row 1: HeaderTopCapsule puts group count to the right of the title; no sync button.
      final headerFinder = find.byType(TopPageHeader);
      expect(
        find.descendant(
          of: headerFinder,
          matching: find.byType(HeaderTopCapsule),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.sync_rounded), findsNothing);
      expect(
        find.byKey(const ValueKey('collection_add_group_button')),
        findsOneWidget,
      );

      // Row 2: search capsule on the left, circular sort button on the right.
      final searchCapsuleFinder = find.descendant(
        of: headerFinder,
        matching: find.byType(AppSearchCapsule),
      );
      final groupSortFinder = find.byKey(
        const ValueKey('collection_group_sort_button'),
      );
      expect(searchCapsuleFinder, findsOneWidget);
      expect(groupSortFinder, findsOneWidget);
      final titleRect = tester.getRect(
        find.text(fixture.languageProvider.tr('collection_title')),
      );
      final searchRect = tester.getRect(searchCapsuleFinder);
      final sortRect = tester.getRect(groupSortFinder);
      expect(searchRect.top, greaterThan(titleRect.bottom));
      expect(sortRect.left, greaterThanOrEqualTo(searchRect.right));

      // Group card has no play or more_vert buttons and matches library card metrics.
      final groupCardFinder = find.byType(CollectionCardSurface);
      expect(groupCardFinder, findsOneWidget);
      expect(
        find.descendant(
          of: groupCardFinder,
          matching: find.byIcon(Icons.play_arrow_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: groupCardFinder,
          matching: find.byIcon(Icons.more_vert_rounded),
        ),
        findsNothing,
      );
      final groupCardRect = tester.getRect(groupCardFinder);
      expect(groupCardRect.left, LibraryLikeCardMetrics.listHorizontalPadding);
      expect(
        surfaceSize.width - groupCardRect.right,
        LibraryLikeCardMetrics.listHorizontalPadding,
      );
      expect(groupCardRect.height, LibraryLikeCardMetrics.rootTileHeight);

      // Long-pressing a group enters selection mode with LibrarySelectionHeader.
      await tester.longPress(groupCardFinder);
      await tester.pumpAndSettle();
      expect(find.byType(LibrarySelectionHeader), findsOneWidget);
      expect(
        find.byKey(ValueKey('collection_selection_$groupId')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('collection_groups_exit_selection_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LibrarySelectionHeader), findsNothing);

      // Open group detail and verify 2-row header, expandable search, work card metrics + selection mode.
      await tester.tap(groupCardFinder);
      await tester.pumpAndSettle();
      final detailPlayFinder = find.byKey(
        const ValueKey('collection_play_all_button'),
      );
      final detailQueueFinder = find.byKey(
        const ValueKey('collection_create_queue_button'),
      );
      final detailSearchFinder = find.byKey(
        const ValueKey('collection_member_search_button'),
      );
      final detailSortFinder = find.byKey(
        const ValueKey('collection_member_sort_button'),
      );
      final detailAddFinder = find.byKey(
        const ValueKey('collection_member_add_button'),
      );
      final detailCategoryFinder = find.byType(
        HeaderSegmentedCategoryBar<String>,
      );
      expect(detailPlayFinder, findsOneWidget);
      expect(detailQueueFinder, findsOneWidget);
      expect(detailSearchFinder, findsOneWidget);
      expect(detailSortFinder, findsOneWidget);
      expect(detailAddFinder, findsOneWidget);
      expect(detailCategoryFinder, findsOneWidget);
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);

      // Row 1: play, create queue, group name, and count are in the same HeaderTopCapsule.
      final detailCapsuleFinder = find.byType(HeaderTopCapsule);
      expect(detailCapsuleFinder, findsOneWidget);
      expect(
        find.descendant(of: detailCapsuleFinder, matching: detailPlayFinder),
        findsOneWidget,
      );
      expect(
        find.descendant(of: detailCapsuleFinder, matching: detailQueueFinder),
        findsOneWidget,
      );

      // Row 2: left category bar, right circular buttons in order: search -> add -> sort.
      final detailPlayRect = tester.getRect(detailPlayFinder);
      final detailQueueRect = tester.getRect(detailQueueFinder);
      final detailSearchRect = tester.getRect(detailSearchFinder);
      final detailAddRect = tester.getRect(detailAddFinder);
      final detailSortRect = tester.getRect(detailSortFinder);
      final detailCategoryRect = tester.getRect(detailCategoryFinder);
      expect(
        detailSearchRect.left,
        greaterThanOrEqualTo(detailCategoryRect.right),
      );
      expect(detailAddRect.left, greaterThan(detailSearchRect.right));
      expect(detailSortRect.left, greaterThan(detailAddRect.right));
      // Play and create-queue buttons sit flush with zero gap between their 32x32 circular highlights.
      final detailCapsuleRect = tester.getRect(detailCapsuleFinder);
      final expectedHighlightDiameter =
          detailSortRect.height - HeaderFloatingButton.highlightInset * 2;
      expect(
        detailPlayRect.size,
        Size.square(expectedHighlightDiameter),
      );
      expect(
        detailQueueRect.size,
        Size.square(expectedHighlightDiameter),
      );
      expect(detailQueueRect.left - detailPlayRect.right, closeTo(2, 0.5));
      expect(
        detailCapsuleRect.right - detailQueueRect.right,
        closeTo(HeaderFloatingButton.highlightInset, 0.5),
      );
      for (final buttonFinder in [detailPlayFinder, detailQueueFinder]) {
        final ink = tester.widget<InkWell>(
          find.descendant(of: buttonFinder, matching: find.byType(InkWell)),
        );
        expect(ink.customBorder, const CircleBorder());
        final pathBounds = ink.customBorder!
            .getOuterPath(Offset.zero & tester.getSize(buttonFinder))
            .getBounds();
        expect(pathBounds.width, closeTo(expectedHighlightDiameter, 0.01));
        expect(pathBounds.height, closeTo(expectedHighlightDiameter, 0.01));
      }

      // Switching category updates the displayed work count in HeaderTopCapsule.
      expect(tester.widget<HeaderTopCapsule>(detailCapsuleFinder).dataCount, 2);
      await tester.tap(
        find.descendant(
          of: detailCategoryFinder,
          matching: find.text(fixture.languageProvider.tr('collection_local')),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<HeaderTopCapsule>(detailCapsuleFinder).dataCount, 1);
      await tester.tap(
        find.descendant(
          of: detailCategoryFinder,
          matching: find.text(fixture.languageProvider.tr('collection_all')),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<HeaderTopCapsule>(detailCapsuleFinder).dataCount, 2);

      // Tapping search opens a dedicated CollectionSearchPage scoped to this collection.
      await tester.tap(detailSearchFinder);
      await tester.pumpAndSettle();
      expect(find.byType(CollectionSearchPage), findsOneWidget);
      expect(find.byType(AppSearchPageScaffold<void>), findsOneWidget);
      expect(
        find.byKey(const ValueKey('collection_search_suggestions')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('app_search_field')),
        'Online',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('collection_search_results')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(CollectionSearchPage),
          matching: find.byType(CollectionWorkTile),
        ),
        findsOneWidget,
      );
      // Pop search page back to the collection detail page.
      await tester.tap(find.byKey(const ValueKey('app_search_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app_search_close')));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionSearchPage), findsNothing);

      final workTiles = find.byType(CollectionWorkTile);
      expect(workTiles, findsNWidgets(2));
      final firstTileRect = tester.getRect(workTiles.first);
      expect(firstTileRect.left, LibraryLikeCardMetrics.listHorizontalPadding);
      expect(
        surfaceSize.width - firstTileRect.right,
        LibraryLikeCardMetrics.listHorizontalPadding,
      );
      expect(firstTileRect.height, LibraryLikeCardMetrics.rootTileHeight);

      await tester.longPress(workTiles.first);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('collection_works_batch_selection_header')),
        findsOneWidget,
      );
      expect(
        find.byTooltip(fixture.languageProvider.tr('collection_choose')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('collection_works_batch_copy_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('collection_works_batch_move_button')),
        findsNothing,
      );
      final checkmarks = tester.widgetList<SelectionCheckmark>(
        find.descendant(
          of: workTiles.first,
          matching: find.byType(SelectionCheckmark),
        ),
      );
      expect(checkmarks.any((c) => c.isSelected), isTrue);
      final firstActions = tester.widgetList<LibraryLikeCardActions>(
        find.descendant(
          of: workTiles.first,
          matching: find.byType(LibraryLikeCardActions),
        ),
      );
      expect(
        firstActions.every((a) => a.onPlay == null && a.onAdd == null),
        isTrue,
      );

      await tester.tap(workTiles.last);
      await tester.pumpAndSettle();
      for (final action in ['play', 'add', 'queue']) {
        expect(
          find
              .byKey(ValueKey('collection_works_batch_${action}_button'))
              .hitTestable(),
          findsOneWidget,
        );
      }
      await tester.tap(
        find.byKey(const ValueKey('collection_works_exit_selection_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LibrarySelectionHeader), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('collection page animates adding, removing, and undoing groups and works', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(360, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = TestCollectionStore();
    final c = CollectionController(store, catalog: () => [first]);
    await c.settled;
    final groupId = await c.saveGroup('Night');
    await c.setMembership([first], {groupId: true});
    c.dispose();

    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(store.dispose);
    addTearDown(fixture.dispose);
    await tester.pumpWidget(
      fixture.build(
        const CollectionPage(),
        overrides: [
          collectionStoreProvider.overrideWithValue(store),
          workLibraryDisplayModeProvider.overrideWithValue(
            WorkLibraryDisplayMode.list,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(CollectionPage)),
    );
    final controller = container.read(collectionControllerProvider)!;
    final removalService = fixture.undoableRemovalService;

    Finder count(int value) => find.byWidgetPredicate(
      (widget) =>
          widget is LibraryLikeDetailInfoLine &&
          widget.text == fixture.languageProvider.tr('collection_count', {'count': value}),
    );
    expect(count(1), findsOneWidget);
    final memberWorkId = controller.group(groupId)!.items.single.work.id;
    await removalService.stage(
      UndoableRemovalAction(
        key: UndoableRemovalKey('collection_member', '$groupId:$memberWorkId'),
        commit: () {},
        undo: () {},
      ),
    );
    await tester.pumpAndSettle();
    expect(count(0), findsOneWidget);
    expect(controller.group(groupId)!.items, hasLength(1));
    await removalService.undoPending();
    await tester.pumpAndSettle();
    expect(count(1), findsOneWidget);

    // Groups list uses AnimatedReorder and UndoableRemovalTransition.
    expect(find.byType(AnimatedReorder), findsOneWidget);
    expect(find.byType(UndoableRemovalTransition), findsOneWidget);

    // Adding a new group animates in from 0 height via SizeTransition.
    final addedGroupId = await controller.saveGroup('Morning');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final addedGroupFinder = find.byKey(
      ValueKey<String>('collection_group:$addedGroupId'),
    );
    expect(addedGroupFinder, findsOneWidget);
    final midAddSize = tester.widget<SizeTransition>(
      find.descendant(
        of: addedGroupFinder,
        matching: find.byType(SizeTransition),
      ),
    );
    expect(midAddSize.sizeFactor.value, greaterThan(0));
    expect(midAddSize.sizeFactor.value, lessThan(1));
    await tester.pumpAndSettle();
    expect(
      tester.widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule)).dataCount,
      2,
    );

    // Deleting a group skips confirmation, collapses via UndoableRemovalTransition, and supports undo.
    await tester.longPress(addedGroupFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(Dialog), findsNothing);
    expect(
      find.text(fixture.languageProvider.tr('collection_deleted')),
      findsOneWidget,
    );
    final groupRemovalTransition = tester.widget<UndoableRemovalTransition>(
      find.descendant(
        of: addedGroupFinder,
        matching: find.byType(UndoableRemovalTransition),
      ),
    );
    expect(groupRemovalTransition.hidden, isTrue);
    expect(
      tester
          .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule).hitTestable())
          .dataCount,
      1,
    );
    // Undo via the feedback banner restores the group smoothly before deletion commits.
    await tester.pump(const Duration(milliseconds: 220));
    await tester.tap(find.textContaining(fixture.languageProvider.tr('undo')));
    await tester.pumpAndSettle();
    expect(controller.group(addedGroupId), isNotNull);
    expect(
      tester.widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule)).dataCount,
      2,
    );

    // Open group detail: adding a work animates in, removing collapses + supports undo + commit.
    await tester.tap(find.byKey(ValueKey<String>('collection_group:$groupId')));
    await tester.pumpAndSettle();
    expect(find.byType(AnimatedReorder), findsOneWidget);

    await controller.setMembership([remote], {groupId: true});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final addedMemberFinder = find.byKey(
      ValueKey<String>('collection_member:${remote.id}'),
    );
    expect(addedMemberFinder, findsOneWidget);
    final memberAddSize = tester.widget<SizeTransition>(
      find.descendant(
        of: addedMemberFinder,
        matching: find.byType(SizeTransition),
      ),
    );
    expect(memberAddSize.sizeFactor.value, greaterThan(0));
    expect(memberAddSize.sizeFactor.value, lessThan(1));
    await tester.pumpAndSettle();
    expect(
      tester.widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule)).dataCount,
      2,
    );

    // Long-press and remove the added work; it collapses with UndoableRemovalTransition.
    await tester.longPress(addedMemberFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.remove_circle_outline_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final memberRemovalTransition = tester.widget<UndoableRemovalTransition>(
      find.descendant(
        of: addedMemberFinder,
        matching: find.byType(UndoableRemovalTransition),
      ),
    );
    expect(memberRemovalTransition.hidden, isTrue);
    expect(
      tester
          .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule).hitTestable())
          .dataCount,
      1,
    );

    // Undo via the feedback banner restores it in place, then commit actually removes it.
    await tester.pump(const Duration(milliseconds: 220));
    await tester.tap(find.textContaining(fixture.languageProvider.tr('undo')));
    await tester.pumpAndSettle();
    expect(controller.group(groupId)!.items, hasLength(2));
    expect(
      tester.widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule)).dataCount,
      2,
    );

    await tester.longPress(addedMemberFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.remove_circle_outline_rounded));
    await tester.pump();
    await removalService.commitPending();
    await tester.pumpAndSettle();
    expect(controller.group(groupId)!.items, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('collection search publishes the completed subtitle probe', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    final store = TestCollectionStore();
    final subtitles = _DelayedCollectionSubtitles();
    const path = '/collection/custom.mp3';
    final work = CollectionWork.local(
      AudioDetailTarget.singleAudioFile(path),
      title: 'Custom subtitle',
    );
    final controller = CollectionController(store, catalog: () => [work]);
    addTearDown(fixture.dispose);
    addTearDown(store.dispose);
    addTearDown(subtitles.dispose);
    final groupId = await controller.saveGroup('Custom');
    await controller.setMembership([work], {groupId: true});
    await tester.pumpWidget(
      fixture.build(
        CollectionSearchPage(groupId: groupId),
        subtitleService: subtitles,
        overrides: [
          collectionControllerProvider.overrideWith((_) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    tester
        .widget<AppSearchElementTabs>(find.byType(AppSearchElementTabs))
        .onFiltersChanged((
          hasSubtitle: true,
          minimumRating: null,
          minimumUserRating: null,
          listenStatus: null,
          minimumDuration: null,
          maximumDuration: null,
          firstReleaseDate: null,
          lastReleaseDate: null,
        ));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('app_search_field')),
      'Custom',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(subtitles.probes, 1);
    expect(find.byType(CollectionWorkTile), findsNothing);
    subtitles.paths.complete([path]);
    await tester.pumpAndSettle();
    expect(find.byType(CollectionWorkTile), findsOneWidget);
    expect(subtitles.probes, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'CollectionSearchPage scopes suggestions and search results strictly to the target collection',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(const Size(360, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final inGroup = CollectionWork.online(
        AsmrWork.fromJson(const {
          'id': 200001,
          'title': 'Whisper Inside Group',
          'sourceId': 'RJ200001',
          'sourceType': 'DLsite',
          'vas': [
            {'name': 'VoiceInside'},
          ],
          'tags': [
            {'name': 'TagInside'},
          ],
        }),
      );
      final outsideGroup = CollectionWork.online(
        AsmrWork.fromJson(const {
          'id': 200002,
          'title': 'Whisper Outside Group',
          'sourceId': 'RJ200002',
          'sourceType': 'DLsite',
          'vas': [
            {'name': 'VoiceOutside'},
          ],
          'tags': [
            {'name': 'TagOutside'},
          ],
        }),
      );

      final store = TestCollectionStore();
      final c = CollectionController(store, catalog: () => []);
      await c.settled;
      final groupA = await c.saveGroup('Group A');
      final groupB = await c.saveGroup('Group B');
      await c.setMembership([inGroup], {groupA: true});
      await c.setMembership([outsideGroup], {groupB: true});
      c.dispose();

      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(store.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          CollectionSearchPage(groupId: groupA),
          overrides: [
            collectionStoreProvider.overrideWithValue(store),
            workLibraryDisplayModeProvider.overrideWithValue(
              WorkLibraryDisplayMode.list,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Suggestions only include voice actors and tags from Group A.
      expect(find.text('VoiceInside'), findsOneWidget);
      expect(find.text('TagInside'), findsOneWidget);
      expect(find.text('VoiceOutside'), findsNothing);
      expect(find.text('TagOutside'), findsNothing);

      // Searching a shared keyword only returns works from Group A.
      await tester.enterText(
        find.byKey(const ValueKey('app_search_field')),
        'Whisper',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.byType(CollectionWorkTile), findsOneWidget);
      expect(
        tester
            .widget<CollectionWorkTile>(find.byType(CollectionWorkTile))
            .work
            .title,
        'Whisper Inside Group',
      );
      expect(find.text('Whisper Outside Group'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'collection groups support single rename and multi-select deletion with undo on ${platform.name}',
      (tester) async {
        final desktop = platform == TargetPlatform.windows;
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.binding.setSurfaceSize(
          desktop ? const Size(960, 600) : const Size(360, 680),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = TestCollectionStore();
        final seed = CollectionController(store, catalog: () => [first]);
        await seed.settled;
        final groupA = await seed.saveGroup('Alpha');
        final groupB = await seed.saveGroup('Beta');
        final groupC = await seed.saveGroup('Gamma');
        await seed.setMembership([first], {groupA: true});
        await seed.setMembership([remote], {groupB: true});
        seed.dispose();

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(store.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const CollectionPage(),
            overrides: [
              collectionStoreProvider.overrideWithValue(store),
              workLibraryDisplayModeProvider.overrideWithValue(
                WorkLibraryDisplayMode.list,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(CollectionPage)),
        );
        final controller = container.read(collectionControllerProvider)!;
        final removalService = fixture.undoableRemovalService;
        final tr = fixture.languageProvider.tr;
        final finderA = find.byKey(
          ValueKey<String>('collection_group:$groupA'),
        );
        final finderB = find.byKey(
          ValueKey<String>('collection_group:$groupB'),
        );
        final finderC = find.byKey(
          ValueKey<String>('collection_group:$groupC'),
        );

        // On Windows, right-click single delete also skips confirmation and shows undo feedback.
        if (desktop) {
          await tester.tapAt(
            tester.getCenter(finderC),
            buttons: kSecondaryMouseButton,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(tr('collection_delete')).last);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 220));
          expect(find.byType(Dialog), findsNothing);
          expect(find.text(tr('collection_deleted')), findsOneWidget);
          expect(
            tester
                .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule))
                .dataCount,
            2,
          );
          await tester.tap(find.textContaining(tr('undo')));
          await tester.pumpAndSettle();
          expect(controller.group(groupC), isNotNull);
          expect(
            tester
                .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule))
                .dataCount,
            3,
          );
        }

        final rename = find.byKey(
          const ValueKey('collection_groups_batch_rename_button'),
        );
        await tester.longPress(finderA);
        await tester.pumpAndSettle();
        await tester.tap(rename);
        await tester.pumpAndSettle();
        final input = find.byType(TextField);
        expect(tester.widget<TextField>(input).controller!.text, 'Alpha');
        await tester.enterText(input, 'Draft');
        await tester.tap(find.text(tr('cancel')));
        await tester.pumpAndSettle();
        expect(controller.group(groupA)!.name, 'Alpha');
        await tester.tap(rename);
        await tester.pumpAndSettle();
        await tester.enterText(input, 'Renamed');
        await tester.tap(find.text(tr('confirm')));
        await tester.pumpAndSettle();
        expect(controller.group(groupA)!.name, 'Renamed');
        expect(find.text('Renamed'), findsOneWidget);

        await tester.tap(finderC);
        await tester.pumpAndSettle();
        expect(rename, findsNothing);
        expect(find.byType(LibrarySelectionHeader), findsOneWidget);
        final batchDeleteButton = find.byKey(
          const ValueKey('collection_groups_batch_deleteGroup_button'),
        );
        expect(batchDeleteButton, findsOneWidget);

        // Tap delete: no confirmation dialog, exits selection mode, shows batch undo prompt.
        await tester.tap(batchDeleteButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(Dialog), findsNothing);
        // The outgoing header stays mounted during the cross-fade.
        expect(batchDeleteButton.hitTestable(), findsNothing);
        expect(
          find.text(tr('items_removed_count', {'count': 2})),
          findsOneWidget,
        );
        expect(
          tester
              .widget<UndoableRemovalTransition>(
                find.descendant(
                  of: finderA,
                  matching: find.byType(UndoableRemovalTransition),
                ),
              )
              .hidden,
          isTrue,
        );
        expect(
          tester
              .widget<UndoableRemovalTransition>(
                find.descendant(
                  of: finderB,
                  matching: find.byType(UndoableRemovalTransition),
                ),
              )
              .hidden,
          isFalse,
        );
        expect(
          tester
              .widget<UndoableRemovalTransition>(
                find.descendant(
                  of: finderC,
                  matching: find.byType(UndoableRemovalTransition),
                ),
              )
              .hidden,
          isTrue,
        );
        expect(
          tester
              .widget<HeaderTopCapsule>(
                find.byType(HeaderTopCapsule).hitTestable(),
              )
              .dataCount,
          1,
        );

        // Undo restores both selected groups.
        await tester.pump(kAppFadeDuration);
        await tester.pump();
        expect(find.byType(LibrarySelectionHeader), findsNothing);
        await tester.tap(find.textContaining(tr('undo')));
        await tester.pumpAndSettle();
        expect(controller.group(groupA), isNotNull);
        expect(controller.group(groupB), isNotNull);
        expect(controller.group(groupC), isNotNull);
        expect(
          tester
              .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule))
              .dataCount,
          3,
        );

        // Multi-select delete again and commit pending removals permanently.
        await tester.longPress(finderA);
        await tester.pumpAndSettle();
        await tester.tap(finderC);
        await tester.pumpAndSettle();
        await tester.tap(batchDeleteButton);
        await tester.pump();
        var reloads = 0;
        controller.addListener(() => reloads++);
        await removalService.commitPending();
        await tester.pumpAndSettle();
        expect(reloads, 1);

        expect(controller.group(groupA), isNull);
        expect(controller.group(groupB), isNotNull);
        expect(controller.group(groupC), isNull);
        expect(controller.groups.map((g) => g.id), [groupB]);
        expect(
          tester
              .widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule))
              .dataCount,
          1,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}
