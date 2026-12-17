import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/item_actions.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_ui_helpers.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  testWidgets(
    'selection bar keeps priority winners in menu order as width changes',
    (tester) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      Future<void> check(
        double width,
        List<ItemAction> expected, {
        bool queueAvailable = true,
        bool removable = true,
        bool libraryActions = false,
        int count = 2,
      }) async {
        final actions = resolveItemActions(language, {
          ItemAction.play: () {},
          ItemAction.playlist: () {},
          ItemAction.queue: queueAvailable ? () {} : null,
          ItemAction.collect: () {},
          if (libraryActions) ItemAction.download: () {},
          if (libraryActions) ItemAction.pin: () {},
          if (removable) ItemAction.remove: () {},
        }, selecting: true, count: count);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: width,
                child: ItemActionBar(
                  actions: actions,
                  prefix: 'test_',
                  selectedCount: count,
                ),
              ),
            ),
          ),
        );
        final bar = find.byType(ItemActionBar);
        final buttons = find.descendant(
          of: bar,
          matching: find.byType(IconButton),
        );
        expect(
          tester
              .widgetList<IconButton>(buttons)
              .map((button) => button.tooltip),
          expected.map((action) => language.tr(action.label)),
        );
        expect(
          find.descendant(of: bar, matching: find.byType(Scrollable)),
          findsNothing,
        );
        final dividers = find.descendant(
          of: bar,
          matching: find.byType(VerticalDivider),
        );
        expect(
          dividers,
          findsNWidgets(
            (expected.contains(ItemAction.collect) ||
                        expected.contains(ItemAction.pin)
                    ? 1
                    : 0) +
                (expected.contains(ItemAction.download) ? 1 : 0) +
                (expected.contains(ItemAction.remove) && expected.length > 1
                    ? 1
                    : 0),
          ),
        );
        if (expected.length > 1) {
          for (var i = 1; i < expected.length; i++) {
            expect(
              tester.getCenter(buttons.at(i)).dx -
                  tester.getCenter(buttons.at(i - 1)).dx,
              greaterThanOrEqualTo(44),
            );
          }
        }
        expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
        expect(tester.takeException(), isNull);
      }

      await check(31.9, []);
      await check(32, [ItemAction.play], count: 1);
      await check(32, [ItemAction.queue]);
      await check(87.9, [ItemAction.queue]);
      await check(88, [ItemAction.play, ItemAction.remove], count: 1);
      await check(88, [ItemAction.queue, ItemAction.remove]);
      await check(96, [
        ItemAction.playlist,
        ItemAction.queue,
      ], removable: false);
      await check(144, [
        ItemAction.playlist,
        ItemAction.collect,
        ItemAction.remove,
      ], queueAvailable: false);
      await check(175.9, [
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.remove,
      ]);
      await check(176, [
        ItemAction.play,
        ItemAction.playlist,
        ItemAction.collect,
        ItemAction.remove,
      ], count: 1);
      await check(176, [
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.collect,
        ItemAction.remove,
      ]);
      await check(219.9, [
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.pin,
        ItemAction.remove,
      ], libraryActions: true);
      await check(220, [
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.collect,
        ItemAction.pin,
        ItemAction.remove,
      ], libraryActions: true);
      await check(288, [
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.collect,
        ItemAction.pin,
        ItemAction.download,
        ItemAction.remove,
      ], libraryActions: true);
      await check(320, [
        ItemAction.play,
        ItemAction.playlist,
        ItemAction.queue,
        ItemAction.collect,
        ItemAction.remove,
      ]);
    },
  );

  testWidgets(
    'Windows selection bar moves overflowing batch actions into a More menu',
    (tester) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      final invoked = <ItemAction>[];
      final actions = resolveItemActions(language, {
        ItemAction.play: () => invoked.add(ItemAction.play),
        ItemAction.playlist: () => invoked.add(ItemAction.playlist),
        ItemAction.queue: () => invoked.add(ItemAction.queue),
        ItemAction.collect: () => invoked.add(ItemAction.collect),
        ItemAction.remove: () => invoked.add(ItemAction.remove),
      }, selecting: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: SizedBox(
              width: 132,
              child: ItemActionBar(
                actions: actions,
                prefix: 'win_',
                selectedCount: 1,
              ),
            ),
          ),
        ),
      );
      final moreButton = find.byKey(const ValueKey('win_batch_more_button'));
      expect(moreButton, findsOneWidget);
      // 3 slots = 2 direct priority actions (play, remove) + More menu.
      expect(
        find.byKey(const ValueKey('win_batch_play_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('win_batch_remove_button')),
        findsOneWidget,
      );
      await tester.tap(moreButton);
      await tester.pumpAndSettle();
      // All overflowing commands are accessible in the More menu.
      expect(find.text(language.tr(ItemAction.playlist.label)), findsOneWidget);
      expect(find.text(language.tr(ItemAction.queue.label)), findsOneWidget);
      expect(find.text(language.tr(ItemAction.collect.label)), findsOneWidget);
      await tester.tap(find.text(language.tr(ItemAction.collect.label)));
      await tester.pumpAndSettle();
      expect(invoked, [ItemAction.collect]);
    },
  );

  test(
    'item commands share ordering and hide unavailable and single-only actions',
    () {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      final commands = <ItemAction, VoidCallback?>{
        ItemAction.remove: () {},
        ItemAction.edit: () {},
        ItemAction.select: () {},
        ItemAction.queue: null,
        ItemAction.rename: () {},
        ItemAction.review: () {},
        ItemAction.playlist: () {},
      };
      List<ItemAction> actions(int count, {bool selecting = true}) =>
          resolveItemActions(
            language,
            commands,
            count: count,
            selecting: selecting,
          ).map((entry) => entry.action).toList();
      final popup = availableMenuEntries(
        resolveItemActions(language, commands),
      );
      expect(popup.map((entry) => entry.label), [
        language.tr('collection_add_playlist'),
        '',
        language.tr('work_review_action'),
        '',
        language.tr('edit'),
        language.tr('rename'),
        language.tr('select_multiple'),
        '',
        language.tr('remove'),
      ]);
      expect(availableMenuEntries(popup), hasLength(popup.length));
      expect(actions(0), isEmpty);
      expect(actions(1, selecting: false), [
        ItemAction.playlist,
        ItemAction.review,
        ItemAction.edit,
        ItemAction.rename,
        ItemAction.select,
        ItemAction.remove,
      ]);
      expect(actions(1), [
        ItemAction.playlist,
        ItemAction.review,
        ItemAction.edit,
        ItemAction.rename,
        ItemAction.remove,
      ]);
      expect(actions(2), [ItemAction.playlist, ItemAction.remove]);
      expect(
        availableMenuEntries<int>(const [
          UnifiedMenuEntry.divider(),
          UnifiedMenuEntry.action(value: 1, label: 'first'),
          UnifiedMenuEntry.divider(),
          UnifiedMenuEntry.action(value: 2, label: 'disabled', enabled: false),
          UnifiedMenuEntry.divider(),
          UnifiedMenuEntry.action(value: 3, label: 'last'),
          UnifiedMenuEntry.divider(),
        ]).map((entry) => entry.value),
        [1, null, 3],
      );
    },
  );

  testWidgets(
    'queue creation remains available with only source queues and mixed pins',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final playback = fixture.runtimeGraph.playback;
      final audio = testMusicTrack(
        name: 'Clip',
        path: '/work/clip.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      );
      final first = playback.createPlaybackQueue('First');
      await playback.addTrackToPlaybackQueue(first.id, audio);
      final selected = ValueNotifier({first.id});
      addTearDown(selected.dispose);
      List<ItemAction> visible = [];
      await tester.pumpWidget(
        fixture.build(
          ValueListenableBuilder<Set<String>>(
            valueListenable: selected,
            builder: (_, ids, _) => Consumer(
              builder: (_, ref, child) {
                visible = PlaylistBatchActions.actions(
                  ref,
                  ids,
                  pinned: (id) => id == first.id,
                  pin: () {},
                  edit: () {},
                  exit: () {},
                ).map((entry) => entry.action).toList();
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(visible, contains(ItemAction.queue));
      expect(visible, contains(ItemAction.unpin));
      expect(visible, contains(ItemAction.edit));
      final second = playback.createPlaybackQueue('Second');
      await tester.pumpAndSettle();
      expect(visible, contains(ItemAction.queue));
      selected.value = {first.id, second.id};
      await playback.addTrackToPlaybackQueue(second.id, audio);
      await tester.pumpAndSettle();
      expect(visible, contains(ItemAction.queue));
      expect(visible, isNot(contains(ItemAction.pin)));
      expect(visible, isNot(contains(ItemAction.unpin)));
      expect(visible, isNot(contains(ItemAction.edit)));
    },
  );

  testWidgets(
    'append copies queue entries in order and excludes all source queues',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final playback = fixture.runtimeGraph.playback;
      final audio = testMusicTrack(
        name: 'Clip',
        path: '/work/clip.mp3',
        groupKey: '/work',
        groupTitle: 'Work',
      );
      final source = playback.createPlaybackQueue('Source');
      final next = playback.createPlaybackQueue('Next');
      final target = playback.createPlaybackQueue('Destination');
      await playback.addWorkToPlaybackQueue(
        source.id,
        title: 'Work',
        tracks: [audio, audio],
      );
      await playback.addTrackToPlaybackQueue(next.id, audio);
      await playback.addTrackToPlaybackQueue(target.id, audio);
      final original = target.playbackQueue!.entries.single;
      var added = false;
      await tester.pumpWidget(
        fixture.build(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => PlaylistBatchActions.appendToQueue(ref, [
                source.id,
                next.id,
              ], onAdded: () => added = true),
              child: const Text('append'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('append'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('queue_target_new')), findsOneWidget);
      expect(find.text('Source'), findsNothing);
      expect(find.text('Next'), findsNothing);
      await tester.tap(find.text('Destination'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(fixture.languageProvider.tr('confirm')));
      await tester.pumpAndSettle();
      expect(added, isTrue);
      final entries = target.playbackQueue!.entries;
      expect(entries.first, original);
      expect(entries.map((entry) => entry.kind), [
        PlaybackQueueEntryKind.track,
        PlaybackQueueEntryKind.work,
        PlaybackQueueEntryKind.track,
      ]);
      expect(entries[1].tracks, [audio, audio]);
      expect(entries[1].id, isNot(source.playbackQueue!.entries.single.id));
      expect(target.state.playing, isFalse);
    },
  );

  group('Playlist batch selection header rendering and transitions', () {
    testWidgets(
      'playlist multi-select top capsule stays expanded when scrolling',
      (tester) async {
        setTestViewport(tester, const Size(500, 700));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);

        final tracks = [
          for (var i = 1; i <= 16; i++)
            testMusicTrack(
              name: 'Track $i',
              path: PathMatcher.normalize('/library/work$i/01.mp3'),
              groupKey: PathMatcher.normalize('/library/work$i'),
              groupTitle: 'Work $i',
            ),
        ];
        fixture.runtimeGraph.library.addTracks(tracks, persist: false);
        final sessions = [
          for (final track in tracks)
            fixture.runtimeGraph.playback.createTrackSession(track),
        ];
        fixture.playbackService.syncSlice(
          activeSessions: sessions,
          playingSessionCount: 0,
          focusedSessionId: sessions.first.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        await tester.longPress(find.text('Track 1'));
        await tester.pumpAndSettle();

        final rollingCount = find.byType(AppRollingNumber);
        Finder digit(String value) =>
            find.descendant(of: rollingCount, matching: find.text(value));
        await tester.tap(find.text('Track 2'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(digit('1'), findsOneWidget);
        expect(digit('2'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(digit('1'), findsNothing);
        expect(digit('2'), findsOneWidget);
        await tester.tap(find.text('Track 2'));
        await tester.pumpAndSettle();

        final headerFinder = find.byKey(
          const ValueKey('playlist_batch_selection_header'),
        );
        expect(headerFinder, findsOneWidget);
        expect(
          tester.widget<TopPageHeader>(headerFinder).collapseController,
          isNull,
        );
        final initialCapsuleRect = tester.getRect(
          find.byType(HeaderTopCapsule),
        );

        final scrollable = find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        );
        await tester.drag(scrollable.first, const Offset(0, -320));
        await tester.pumpAndSettle();

        expect(
          tester.getRect(find.byType(HeaderTopCapsule)),
          initialCapsuleRect,
        );
        expect(
          find.text(fixture.languageProvider.tr('multi_select')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '1'}),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'LibraryBatchSelectionHeader keeps top capsule non-collapsible',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);

        await tester.pumpWidget(
          fixture.build(
            LibraryBatchSelectionHeader(
              keyPrefix: 'library',
              i18n: fixture.languageProvider,
              selectedCount: 2,
              actions: const [],
              onExit: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final header = tester.widget<TopPageHeader>(
          find.byKey(const ValueKey('library_batch_selection_header')),
        );
        expect(header.collapseController, isNull);
        expect(find.byType(HeaderTopCapsule), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('multi_select')),
          findsOneWidget,
        );
      },
    );
    testWidgets(
      'selection header renders AppRollingNumber and leading close button',
      (tester) async {
        final selectedCount = ValueNotifier<int>(1);
        addTearDown(selectedCount.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<int>(
                  valueListenable: selectedCount,
                  builder: (context, count, _) {
                    return TopPageHeader(
                      key: const ValueKey('playlist_batch_selection_header'),
                      leading: IconButton(
                        key: const ValueKey('exit_selection_button'),
                        onPressed: () {},
                        icon: const Icon(Icons.close_rounded),
                        tooltip: 'Cancel',
                      ),
                      title: count.toString(),
                      titleWidget: AppRollingNumber(number: count),
                      trailing: const SizedBox(
                        height: 44,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: ValueKey('batch_play_button'),
                              onPressed: null,
                              icon: Icon(Icons.play_arrow_rounded),
                            ),
                            IconButton(
                              key: ValueKey('batch_pin_button'),
                              onPressed: null,
                              icon: Icon(Icons.push_pin_rounded),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('exit_selection_button')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('batch_play_button')), findsOneWidget);
        expect(find.byKey(const ValueKey('batch_pin_button')), findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(find.byType(AppRollingNumber), findsOneWidget);

        selectedCount.value = 2;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('1'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);

        await tester.pumpAndSettle();
        expect(find.text('2'), findsOneWidget);
        expect(find.text('1'), findsNothing);
      },
    );

    testWidgets(
      'selection and pin updates keep card contents and header transition isolated',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        setTestViewport(tester, const Size(500, 800));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);

        final tracks = [
          for (var i = 1; i <= 120; i++)
            testMusicTrack(
              name: 'Session ${i.toString().padLeft(3, '0')}',
              path: PathMatcher.normalize('/library/work$i/01.mp3'),
              groupKey: PathMatcher.normalize('/library/work$i'),
              groupTitle: 'Work $i',
            ),
        ];
        fixture.runtimeGraph.library.addTracks(tracks, persist: false);
        final queueSession = fixture.runtimeGraph.playback.createPlaybackQueue(
          'Large Queue',
        );
        await fixture.runtimeGraph.playback.addPlaybackQueueEntries(
          queueSession.id,
          [
            for (var i = 0; i < tracks.length; i++)
              PlaybackQueueEntry(
                id: 'entry_$i',
                kind: PlaybackQueueEntryKind.track,
                title: tracks[i].displayName,
                tracks: [tracks[i]],
              ),
          ],
        );
        final sessions = [
          queueSession,
          for (final track in tracks)
            fixture.runtimeGraph.playback.createTrackSession(track),
        ];
        fixture.playbackService.syncSlice(
          activeSessions: sessions,
          playingSessionCount: 0,
          focusedSessionId: sessions.first.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        final mountedLabels = find
            .byType(PlaylistAudioLabels)
            .evaluate()
            .toSet();
        final mountedQueueNames = find
            .byKey(ValueKey<String>('playback_queue_name_${queueSession.id}'))
            .evaluate()
            .toSet();
        final mountedCards = {
          ...find.byType(SessionListCard).evaluate(),
          ...find.byType(PlaybackQueueCard).evaluate(),
        };
        final headerTransition = find
            .byType(AppHeaderTransition)
            .evaluate()
            .single;
        expect(mountedLabels, isNotEmpty);
        expect(mountedQueueNames, hasLength(1));

        var cardLabelRebuilds = 0;
        var cardRebuilds = 0;
        var headerTransitionRebuilds = 0;
        final previousHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousHook?.call(element, builtOnce);
          if (!builtOnce) return;
          if (mountedLabels.contains(element) ||
              mountedQueueNames.contains(element)) {
            cardLabelRebuilds++;
          }
          if (mountedCards.contains(element)) {
            cardRebuilds++;
          }
          if (identical(element, headerTransition)) {
            headerTransitionRebuilds++;
          }
        };

        try {
          // Enter selection mode by long-pressing the large queue card.
          await tester.longPress(find.text('Large Queue'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('batch_edit_button')), findsOneWidget);
          expect(cardLabelRebuilds, 0);
          expect(cardRebuilds, 0);
          expect(headerTransitionRebuilds, 0);
          expect(
            find.byKey(
              ValueKey<String>(
                'playlist_selection_indicator_${queueSession.id}',
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.ancestor(
                of: find.byKey(
                  ValueKey<String>(
                    'playlist_selection_indicator_${queueSession.id}',
                  ),
                ),
                matching: find.byType(PlaylistSelectionIndicator),
              ),
              matching: find.byType(RepaintBoundary),
            ),
            findsOneWidget,
          );

          // Selecting another item must not rebuild card labels or AppHeaderTransition.
          await tester.tap(find.text('Session 002'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('batch_edit_button')), findsNothing);
          expect(cardLabelRebuilds, 0);
          expect(cardRebuilds, 0);
          expect(headerTransitionRebuilds, 0);

          // Batch pin exits selection mode and triggers pin indicator without
          // rebuilding card bodies, labels, or AppHeaderTransition.
          await tester.tap(find.byKey(const ValueKey('batch_pin_button')));
          await tester.pumpAndSettle();
          expect(cardLabelRebuilds, 0);
          expect(cardRebuilds, 0);
          expect(headerTransitionRebuilds, 0);
          expect(
            find.byKey(
              ValueKey<String>('playlist_session_pinned_${queueSession.id}'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              ValueKey<String>('playlist_session_pinned_${sessions[2].id}'),
            ),
            findsOneWidget,
          );

          // Single-item pin and unpin reorders must also leave existing cards
          // and their labels un-rebuilt.
          final targetId = sessions[3].id;
          await fixture.settingsRepository.togglePlaylistSessionPinned(
            targetId,
          );
          await tester.pumpAndSettle();
          expect(cardLabelRebuilds, 0);
          expect(cardRebuilds, 0);
          expect(headerTransitionRebuilds, 0);
          expect(
            find.byKey(ValueKey<String>('playlist_session_pinned_$targetId')),
            findsOneWidget,
          );

          await fixture.settingsRepository.togglePlaylistSessionPinned(
            targetId,
          );
          await tester.pumpAndSettle();
          expect(cardLabelRebuilds, 0);
          expect(cardRebuilds, 0);
          expect(headerTransitionRebuilds, 0);
          expect(
            find.byKey(ValueKey<String>('playlist_session_pinned_$targetId')),
            findsNothing,
          );
        } finally {
          debugOnRebuildDirtyWidget = previousHook;
        }
      },
    );

    testWidgets(
      'P1-13: select all, deselect all, long-press toggle, and Back/Escape exit batch selection',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);

        final tracks = [
          for (var i = 1; i <= 3; i++)
            testMusicTrack(
              name: 'Item $i',
              path: PathMatcher.normalize('/library/w$i/01.mp3'),
              groupKey: PathMatcher.normalize('/library/w$i'),
              groupTitle: 'Work $i',
            ),
        ];
        fixture.runtimeGraph.library.addTracks(tracks, persist: false);
        final sessions = [
          for (final track in tracks)
            fixture.runtimeGraph.playback.createTrackSession(track),
        ];
        fixture.playbackService.syncSlice(
          activeSessions: sessions,
          playingSessionCount: 0,
          focusedSessionId: sessions.first.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        // Enter multi-select via long press on Item 1.
        await tester.longPress(find.text('Item 1'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('batch_edit_button')), findsNothing);
        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsOneWidget,
        );

        // Long-press Item 2 toggles it into selection without wiping Item 1.
        await tester.longPress(find.text('Item 2'));
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '2'}),
          ),
          findsOneWidget,
        );

        // Select All selects all 3 sessions.
        final selectAll = find.byKey(const ValueKey('batch_select_all_button'));
        expect(selectAll, findsOneWidget);
        await tester.tap(selectAll);
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '3'}),
          ),
          findsOneWidget,
        );
        expect(
          tester.widget<IconButton>(selectAll).tooltip,
          fixture.languageProvider.tr('deselect_all'),
        );
        await tester.tap(selectAll);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsNothing,
        );

        // Escape exits multi-select cleanly.
        await tester.longPress(find.text('Item 1'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsNothing,
        );

        // Re-enter and verify PopScope intercepts system back to exit selection mode.
        await tester.longPress(find.text('Item 1'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('playlist_batch_selection_header')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'select all is a standalone floating button left of exit and selection actions keep full spacing on narrow portrait',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(340, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final tracks = [
          for (var i = 1; i <= 2; i++)
            testMusicTrack(
              name: 'Item $i',
              path: PathMatcher.normalize('/library/w$i/01.mp3'),
              groupKey: PathMatcher.normalize('/library/w$i'),
              groupTitle: 'Work $i',
            ),
        ];
        fixture.runtimeGraph.library.addTracks(tracks, persist: false);
        final sessions = [
          for (final track in tracks)
            fixture.runtimeGraph.playback.createTrackSession(track),
        ];
        fixture.playbackService.syncSlice(
          activeSessions: sessions,
          playingSessionCount: 0,
          focusedSessionId: sessions.first.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        await tester.longPress(find.text('Item 1'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final header = find.byKey(
          const ValueKey('playlist_batch_selection_header'),
        );
        final pill = find.descendant(
          of: header,
          matching: find.byType(HeaderActionPill),
        );
        final selectAll = find.byKey(const ValueKey('batch_select_all_button'));
        final exit = find.byKey(const ValueKey('exit_selection_button'));

        // Select All sits in its own HeaderFloatingButton left of Exit, not in the left pill.
        expect(find.descendant(of: pill, matching: selectAll), findsNothing);
        final selectAllFloating = find.ancestor(
          of: selectAll,
          matching: find.byType(HeaderFloatingButton),
        );
        final exitFloating = find.ancestor(
          of: exit,
          matching: find.byType(HeaderFloatingButton),
        );
        expect(selectAllFloating, findsOneWidget);
        expect(exitFloating, findsOneWidget);
        final selectAllRect = tester.getRect(selectAllFloating);
        final exitRect = tester.getRect(exitFloating);
        expect(exitRect.left - selectAllRect.right, closeTo(6, 0.01));

        expect(
          find.descendant(
            of: pill,
            matching: find.byType(SingleChildScrollView),
          ),
          findsNothing,
        );
        const buttonKeys = [
          ValueKey('batch_play_button'),
          ValueKey('batch_append_queue_button'),
          ValueKey('batch_pin_button'),
          ValueKey('batch_remove_button'),
        ];
        final rects = [
          for (final key in buttonKeys) tester.getRect(find.byKey(key)),
        ];
        expect(rects.first.width, 44);
        final step = rects[1].center.dx - rects[0].center.dx;
        for (var i = 1; i < rects.length; i++) {
          expect(rects[i].width, closeTo(rects[0].width, 0.01));
          expect(
            rects[i].center.dx - rects[i - 1].center.dx,
            closeTo(step, 0.01),
          );
        }
        final pillSurface = tester.getRect(
          find.descendant(
            of: pill,
            matching: find.byType(HeaderFloatingSurface),
          ),
        );
        expect(selectAllRect.left - pillSurface.right, greaterThanOrEqualTo(6));
      },
    );
  });
}
