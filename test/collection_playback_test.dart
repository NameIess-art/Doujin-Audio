import 'package:doujin_audio/features/work_collection/presentation/collection_play_actions.dart';
import 'package:doujin_audio/features/player/presentation/queue_picker.dart';
import 'dart:async';

import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/work_listen_status_badge.dart';
import 'package:doujin_audio/core/widgets/sliver_masonry_grid.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/features/work_collection/application/collection_playback.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_work.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_picker.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_tile.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'support/runtime_test_models.dart';

class _ReviewedCatalog extends LoadedEmptyAsmrLibraryController {
  _ReviewedCatalog() : super(createTestAsmrServices());

  @override
  AsmrWork? reviewForWork(AsmrWork work) =>
      work.copyWith(listenStatus: WorkListenStatus.listened);
}

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  testWidgets(
    'collection batch adds separate paused sessions and reports skipped works',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final tracks = [
        for (final name in ['one', 'two'])
          testMusicTrack(
            name: name,
            path: 'content://library/$name.mp3',
            groupKey: name,
            groupTitle: name,
            isSingle: true,
          ),
      ];
      fixture.library.addTracks(tracks, persist: false);
      final works = [
        for (final name in ['one', 'missing', 'two'])
          CollectionWork.local(
            AudioDetailTarget.singleAudioFile('content://library/$name.mp3'),
            title: name,
          ),
      ];
      var finished = false;
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => addCollectionWorksToPlaylist(
                context,
                ref,
                works,
                onAdded: () => finished = true,
              ),
              child: const Text('add works'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('add works'));
      await tester.pumpAndSettle();
      expect(finished, isTrue);
      final sessions = fixture.playback.sessions.values;
      expect(
        sessions.map((s) => s.currentTrackPath),
        tracks.map((t) => t.path),
      );
      expect(sessions.every((s) => !s.playbackRequested), isTrue);
      expect(
        find.text(
          fixture.languageProvider.tr('playlist_partial_add', {
            'success': 2,
            'failed': 1,
          }),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('local picker keeps selections across searches', (tester) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    fixture.library.addTracks([
      for (final code in ['RJ123456', 'RJ123457'])
        testMusicTrack(
          name: code,
          path: '/library/$code.mp3',
          groupKey: code,
          groupTitle: code,
          isSingle: true,
        ),
    ], persist: false);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    List<CollectionWork>? picked;
    await tester.pumpWidget(
      fixture.build(
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () async {
              picked = await pickCollectionWorks(context, ref, local: true);
            },
            child: const Text('pick'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    expect(find.byType(CollectionWorkTile), findsNWidgets(2));
    for (final code in ['RJ123456', 'RJ123457']) {
      await tester.enterText(
        find.byKey(const ValueKey('app_search_field')),
        code,
      );
      await tester.pump();
      expect(find.byType(CollectionWorkTile), findsOneWidget);
      await tester.tap(find.byType(CollectionWorkTile));
      await tester.pump();
    }
    await tester.tap(
      find.text(
        fixture.languageProvider.tr('collection_pick_count', {'count': 2}),
      ),
    );
    await tester.pumpAndSettle();
    expect(picked?.map((work) => work.code), ['RJ123456', 'RJ123457']);
  });

  testWidgets(
    'collection picker follows list and grid display mode setting',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.library.addTracks([
        for (final code in ['RJ123456', 'RJ123457'])
          testMusicTrack(
            name: code,
            path: '/library/$code.mp3',
            groupKey: code,
            groupTitle: code,
            isSingle: true,
          ),
      ], persist: false);
      await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
      List<CollectionWork>? picked;
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () async {
                picked = await pickCollectionWorks(context, ref, local: true);
              },
              child: const Text('pick'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();

      expect(find.byType(SliverFixedExtentList), findsOneWidget);
      expect(find.byType(SliverMasonryGrid), findsNothing);
      for (final tile in tester.widgetList<CollectionWorkTile>(
        find.byType(CollectionWorkTile),
      )) {
        expect(tile.gridWidth, isNull);
      }

      await tester.runAsync(
        () => fixture.settings.setWorkLibraryDisplayMode(
          WorkLibraryDisplayMode.grid,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SliverMasonryGrid), findsOneWidget);
      expect(find.byType(SliverFixedExtentList), findsNothing);
      final gridTiles = tester
          .widgetList<CollectionWorkTile>(find.byType(CollectionWorkTile))
          .toList();
      expect(gridTiles, hasLength(2));
      for (final tile in gridTiles) {
        expect(tile.gridWidth, isNotNull);
        expect(tile.gridWidth!, greaterThan(0));
      }

      await tester.tap(find.byType(CollectionWorkTile).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(
          fixture.languageProvider.tr('collection_pick_count', {'count': 1}),
        ),
      );
      await tester.pumpAndSettle();
      expect(picked, hasLength(1));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  CollectionWork local(String name) => CollectionWork.local(
    AudioDetailTarget.libraryRootFolder('/$name'),
    title: name,
  );
  MusicTrack track(String name) => testMusicTrack(
    name: name,
    path: '/$name/track.mp3',
    groupKey: '/$name',
    groupTitle: name,
  );

  final localWork = CollectionWork.local(
    AudioDetailTarget.libraryRootFolder(r'C:\Music\Local Folder'),
    title: 'Local Title',
  );
  final peerWork = CollectionWork.remote(
    RemoteLibraryWork(
      sourceId: 'phone',
      workId: 'peer',
      rjCode: '',
      title: 'Peer Title',
      listenStatus: 'replay',
      folderName: 'Peer Folder',
      circleName: '',
    ),
  );

  testWidgets(
    'collection tiles follow live work name settings',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final catalog = _ReviewedCatalog();
      addTearDown(catalog.dispose);
      final target = localWork.target!;
      fixture.library.detailCacheService.markChanged(
        AudioDetail.empty(
          target,
        ).copyWith(listenStatus: WorkListenStatus.listening),
      );
      final online = CollectionWork.online(
        AsmrWork.fromJson(const {'id': 123456, 'title': 'Online Title'}),
      );
      final restored = CollectionWork.fromItem(online.toItem());
      expect(restored.online!.listenStatus, isNull);
      await tester.pumpWidget(
        fixture.build(
          ListView(
            children: [
              for (final work in [localWork, peerWork, restored])
                CollectionWorkTile(work: work, onTap: () {}),
            ],
          ),
          overrides: [asmrLibraryControllerProvider.overrideWithValue(catalog)],
        ),
      );
      await pumpAndSettleWithAsync(tester);
      final tiles = find.byType(CollectionWorkTile);
      final sources = [
        'collection_local',
        'collection_remote',
        'collection_online',
      ];
      final statuses = [
        WorkListenStatus.listening,
        WorkListenStatus.replay,
        WorkListenStatus.listened,
      ];
      final ribbonColors = <Color>{};
      for (final (i, key) in sources.indexed) {
        final ribbon = find.descendant(
          of: tiles.at(i),
          matching: find.byType(WorkSourceRibbon),
        );
        final badge = find.descendant(
          of: tiles.at(i),
          matching: find.byType(WorkListenStatusBadge),
        );
        expect(
          tester.widget<WorkSourceRibbon>(ribbon).label,
          fixture.languageProvider.tr(key),
        );
        expect(tester.widget<WorkListenStatusBadge>(badge).status, statuses[i]);
        final background = tester.widget<DecoratedBox>(
          find.descendant(of: ribbon, matching: find.byType(DecoratedBox)),
        );
        ribbonColors.add((background.decoration as BoxDecoration).color!);
        expect(
          tester.getCenter(badge).dx,
          lessThan(tester.getCenter(ribbon).dx),
        );
      }
      expect(ribbonColors, hasLength(3));
      for (final name in ['Local Title', 'Peer Title']) {
        expect(find.textContaining(name, findRichText: true), findsOneWidget);
      }
      await fixture.settings.setWorkNameDisplay(WorkNameDisplay.folderName);
      await pumpAndSettleWithAsync(tester);
      for (final name in ['Local Folder', 'Peer Folder']) {
        expect(find.textContaining(name, findRichText: true), findsOneWidget);
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  test(
    'folder names are searchable and used in queues without changing sync data',
    () async {
      final works = [localWork, peerWork];
      final entries = await resolveCollectionEntries(
        works,
        display: WorkNameDisplay.folderName,
        load: (work) async => [track(work.title)],
        cancelled: () => false,
        report: (_) {},
      );
      expect(entries.map((e) => e.title), ['Local Folder', 'Peer Folder']);
      for (final work in works) {
        expect(work.matchesNameOrCode('folder'), isTrue);
        expect(work.matchesNameOrCode('title'), isTrue);
        expect(work.toItem()['title'], work.title);
        expect(work.toItem().values, isNot(contains(work.folderName)));
      }
    },
  );

  test('mixed sources keep a selected audio separate from its work', () async {
    final audio = track('one');
    final items = await resolveCollectionEntries(
      [
        local('work'),
        CollectionWork.local(
          AudioDetailTarget.singleAudioFile(audio.path),
          title: 'single',
        ),
      ],
      load: (work) async => [audio, track('two')],
      cancelled: () => false,
      report: (_) {},
    );
    expect(items.first.kind, PlaybackQueueEntryKind.work);
    expect(items.first.tracks, hasLength(2));
    expect(items.last.kind, PlaybackQueueEntryKind.track);
    expect(items.last.tracks, [audio]);
  });

  testWidgets(
    'queue picker requires an explicit target and appends only the selected audio',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final playback = fixture.runtimeGraph.playback;
      final audio = track('one');
      fixture.library.addTracks([audio], persist: false);
      var loads = 0;
      final prepared = Completer<void>();
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => addAudioToQueue(context, ref, () async {
                loads++;
                if (loads == 3) await prepared.future;
                return audio;
              }),
              child: const Text('append'),
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('append'));
        await tester.pumpAndSettle();
      }

      await open();
      expect(
        find.text(fixture.languageProvider.tr('append_playback_queue')),
        findsOneWidget,
      );
      expect(
        find.text(fixture.languageProvider.tr('no_queue_targets')),
        findsOneWidget,
      );
      expect(playback.sessions, isEmpty);
      expect(loads, 0);
      expect(
        find.text(fixture.languageProvider.tr('new_playback_queue')),
        findsOneWidget,
      );
      await tester.tap(find.text(fixture.languageProvider.tr('cancel')));
      await tester.pumpAndSettle();
      expect(playback.sessions, isEmpty);
      expect(loads, 0);
      final first = playback.createPlaybackQueue('First');
      await open();
      expect(find.text('First'), findsOneWidget);
      await tester.tap(find.text(fixture.languageProvider.tr('cancel')));
      await tester.pumpAndSettle();
      expect(loads, 0);
      final second = playback.createPlaybackQueue('Second');
      for (var i = 0; i < 2; i++) {
        await open();
        await tester.tap(find.byKey(ValueKey('queue_target_${second.id}')));
        await tester.pumpAndSettle();
        expect(loads, i);
        await tester.tap(find.text(fixture.languageProvider.tr('confirm')));
        await tester.pumpAndSettle();
      }
      expect(loads, 2);
      expect(first.playbackQueue!.entries, isEmpty);
      expect(second.playbackQueue!.entries.map((e) => e.kind), [
        PlaybackQueueEntryKind.track,
        PlaybackQueueEntryKind.track,
      ]);
      expect(
        second.playbackQueue!.entries.map((e) => e.id).toSet(),
        hasLength(2),
      );
      expect(second.playbackQueue!.expandedTracks, [audio, audio]);
      expect(second.state.playing, isFalse);
      await open();
      final create = find.byKey(const ValueKey('queue_target_new'));
      final editor = find.byKey(const ValueKey('playback_queue_edit_panel'));
      final route = ModalRoute.of(tester.element(create));
      await tester.tap(create);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(create, findsOneWidget);
      expect(editor, findsNothing);
      expect(create.hitTestable(), findsNothing);
      prepared.complete();
      await tester.pump();
      await tester.pump();
      expect(editor, findsOneWidget);
      await tester.pump(kAppFadeDuration ~/ 2);
      expect(find.byType(AppModalBackground), findsOneWidget);
      expect(ModalRoute.of(tester.element(editor)), same(route));
      for (final child in [create, editor]) {
        final fades = find.ancestor(
          of: child,
          matching: find.byType(AppFadeTransition),
        );
        expect(
          tester
              .widgetList<AppFadeTransition>(fades)
              .map((fade) => fade.opacity.value),
          contains(inExclusiveRange(0.1, 0.9)),
          reason: child.toString(),
        );
      }
      await tester.pumpAndSettle();
      final created = playback.sessions.values.singleWhere(
        (session) => session.id != first.id && session.id != second.id,
      );
      expect(created.playbackQueue!.expandedTracks, [audio]);
      expect(created.state.playing, isFalse);
      expect(loads, 3);
      final lang = fixture.languageProvider;
      expect(find.byKey(const ValueKey('queue_target_new')), findsNothing);
      expect(find.text(lang.tr('edit_queue_audio')), findsNothing);
      expect(find.text(lang.tr('remove_queue')), findsNothing);
      expect(find.text(lang.tr('edit_queue_color')), findsOneWidget);
      await tester.tap(find.text(lang.tr('edit_queue_name')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('playback_queue_name_input')),
        'New mix',
      );
      await tester.tap(find.text(lang.tr('save')));
      await tester.pumpAndSettle();
      expect(created.playbackQueue!.name, 'New mix');
      await tester.tap(find.text(lang.tr('edit_queue_color')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is Material &&
              widget.shape is CircleBorder &&
              widget.color == const Color(0xFF2563EB),
        ),
      );
      await tester.pumpAndSettle();
      expect(created.playbackQueue!.colorValue, 0xFF2563EB);
      await tester.tap(find.byKey(const ValueKey('playback_queue_color_back')));
      await tester.pumpAndSettle();
      expect(find.text(lang.tr('edit_queue_audio')), findsNothing);
      expect(created.playbackQueue!.expandedTracks, [audio]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('queue_target_new')), findsNothing);
      // Allow the focused-session notification refresh to finish on Windows.
      await tester.pump(const Duration(seconds: 1));
      expect(
        await playback.addPlaybackQueueEntries(
          'missing',
          second.playbackQueue!.entries,
        ),
        isFalse,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  test(
    'mixed preparation keeps source order, ignores placeholders and skips empty works',
    () async {
      final online = CollectionWork.online(
        AsmrWork.fromJson(const {
          'title': 'remote',
          'id': 123456,
          'sourceId': 'RJ123456',
        }),
      );
      final placeholder = CollectionWork.fromItem(local('missing').toItem());
      final gate = Completer<List<MusicTrack>>();
      final progress = <int>[];
      final loaded = <String>[];
      final pending = resolveCollectionEntries(
        [local('a'), placeholder, online, local('empty')],
        load: (work) async {
          loaded.add(work.title);
          if (work.title == 'a') return gate.future;
          if (work.title == 'empty') return [];
          return [track('remote')];
        },
        cancelled: () => false,
        report: progress.add,
      );
      await Future<void>.delayed(Duration.zero);
      gate.complete([track('a1'), track('a2')]);
      final entries = await pending;
      expect(loaded, ['a', 'remote', 'empty']);
      expect(entries.map((e) => e.title), ['a', 'remote']);
      expect(entries.first.tracks.map((t) => t.displayName), ['a1', 'a2']);
      expect(entries.first.workRootPath, '/a');
      expect(entries.last.workRootPath, isNull);
      expect(
        entries.every((e) => e.kind == PlaybackQueueEntryKind.work),
        isTrue,
      );
      expect(progress, [1, 2, 3, 4]);
    },
  );

  test(
    'cancelling a large request stops scheduling and discards pending results',
    () async {
      final gate = Completer<List<MusicTrack>>();
      var started = 0;
      var cancelled = false;
      final pending = resolveCollectionEntries(
        List.generate(12, (i) => local('work$i')),
        load: (work) {
          started++;
          return gate.future;
        },
        cancelled: () => cancelled,
        report: (_) => fail('cancelled request reported progress'),
      );
      expect(started, 3);
      cancelled = true;
      gate.complete([track('late')]);
      expect(await pending, isEmpty);
      expect(started, 3);
    },
  );

  test(
    'named queue is independent and empty requests leave existing sessions alone',
    () async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final playback = fixture.runtimeGraph.playback;
      final tracks = [track('first'), track('next')];
      fixture.runtimeGraph.library.addTracks(tracks, persist: false);
      const queue = (name: 'Evening', autoPlay: false);
      final entries = await resolveCollectionEntries(
        [local('first'), local('next')],
        load: (work) async => [
          tracks.firstWhere((track) => track.displayName == work.title),
        ],
        cancelled: () => false,
        report: (_) {},
      );
      expect(
        await launchCollection(playback, Future.value(entries), queue: queue),
        isTrue,
      );
      final session = playback.sessions.values.single;
      expect(session.playbackQueue!.name, 'Evening');
      expect(session.playbackQueue!.expandedTracks, tracks);
      expect(session.state.playing, isFalse);
      expect(
        await launchCollection(playback, Future.value([]), queue: queue),
        isFalse,
      );
      expect(await launchCollection(playback, Future.value()), isFalse);
      expect(playback.sessions.values.single, same(session));
      expect(
        session.playbackQueue!.entries.map((e) => e.id).toSet(),
        hasLength(2),
      );
    },
  );
}
