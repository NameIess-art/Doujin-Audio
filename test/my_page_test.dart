import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:doujin_audio/app/presentation/listening_time_chart.dart';
import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/app/presentation/my_page.dart';
import 'package:doujin_audio/app/presentation/my_tag_management_page.dart';
import 'package:doujin_audio/app/state/listening_activity_provider.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/core/media/path_display.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/interaction_deferred_stream.dart';
import 'package:doujin_audio/features/player/application/listening_activity_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/playback_usage.dart';
import 'package:doujin_audio/features/settings/application/settings_state.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/app_search_suggestions.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPreferences.init();
  });

  testWidgets('returning to My reuses unchanged listening activity', (
    tester,
  ) async {
    UiInteractionCoordinator.instance.resetForTest();
    addTearDown(UiInteractionCoordinator.instance.resetForTest);
    final repository = _ListeningRepository();
    var reads = 0;
    final activity = ListeningActivityService(
      repository: repository,
      readUsage: () async {
        reads++;
        return const [];
      },
      acknowledgeUsage: (_) async {},
      resolveTrack: (_) => null,
      recordInterests: ({required batchId, required contributions}) async {},
    );
    final selectedTab = ValueNotifier(3);
    final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
    addTearDown(fixture.dispose);
    addTearDown(selectedTab.dispose);
    await tester.pumpWidget(
      fixture.build(
        MyPage(tabIndex: 3, activeTabIndexListenable: selectedTab),
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      ),
    );
    await pumpUntilUiIdle(tester);
    await pumpAndSettleWithAsync(tester);
    expect(reads, 1);
    expect(repository.dayReads, 1);
    expect(repository.historyReads, 1);

    selectedTab.value = 0;
    await tester.pump();
    selectedTab.value = 3;
    await pumpUntilUiIdle(tester);
    await pumpAndSettleWithAsync(tester);
    expect(reads, 2);
    expect(repository.dayReads, 1);
    expect(repository.historyReads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'confirmed playback updates history on the open My page',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        notificationsChannel,
        (_) async => {'ok': true},
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(notificationsChannel, null),
      );
      final repository = _ListeningRepository();
      final track = testMusicTrack(
        name: 'Recently played',
        path: '/library/recent.mp3',
        groupKey: '/library/recent',
        groupTitle: 'Recent work',
      );
      var usageReads = 0;
      var batches = <PlaybackUsageBatch>[];
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async {
          usageReads++;
          return batches;
        },
        acknowledgeUsage: (_) async => batches = [],
        resolveTrack: (_) => track,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      final session = fixture.playback.createTrackSession(track);
      final playback = fixture.runtimeGraph.playbackCommands;
      await tester.pumpWidget(
        fixture.build(
          const MyPage(tabIndex: 3),
          overrides: [
            listeningActivityServiceProvider.overrideWithValue(activity),
          ],
        ),
      );
      await pumpUntilUiIdle(tester);
      await pumpAndSettleWithAsync(tester);
      expect(
        find.text(fixture.languageProvider.tr('my_no_history')),
        findsOneWidget,
      );
      final readsBeforePlayback = usageReads;

      final snapshot = NativePlaybackSnapshot.fromMap({
        'sessionId': session.id,
        'path': track.path,
        'playing': true,
        'playWhenReady': true,
        'processingState': 'ready',
      });
      playback.handleNativeSnapshot(snapshot);
      playback.handleNativeSnapshot(snapshot);
      batches = [
        PlaybackUsageBatch(
          id: 'recent-playback',
          days: [
            PlaybackUsageDay(
              date: '2026-11-13',
              totalMs: 500,
              works: [
                PlaybackUsageWork(
                  key: 'recent',
                  path: track.path,
                  milliseconds: 500,
                  lastPlayedAtMs: 500,
                ),
              ],
            ),
          ],
        ),
      ];
      await tester.pump(const Duration(milliseconds: 500));
      await pumpAndSettleWithAsync(tester);
      expect(usageReads, readsBeforePlayback + 1);
      expect(
        find.byKey(const ValueKey('my-history-card-recent')),
        findsOneWidget,
      );
      expect(
        find.text(fixture.languageProvider.tr('my_no_history')),
        findsNothing,
      );

      playback.handleNativeSnapshot(snapshot);
      await tester.pump(const Duration(seconds: 1));
      expect(usageReads, readsBeforePlayback + 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'history paginates past the initial batch and stops at the last page',
    (tester) async {
      final playbackDate = DateTime(2026, 12, 11, 13);
      final repository = _ListeningRepository.withHistory(
        43,
        newestPlayback: playbackDate,
      );
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const MyPage(tabIndex: 3),
          overrides: [
            listeningActivityServiceProvider.overrideWithValue(activity),
          ],
        ),
      );
      await pumpAndSettleWithAsync(tester);
      final rows = find.byType(FileTreeRow);
      final next = find.widgetWithIcon(IconButton, Icons.chevron_right_rounded);
      final previous = find.widgetWithIcon(
        IconButton,
        Icons.chevron_left_rounded,
      );

      expect(rows, findsNWidgets(10));
      expect(tester.widget<IconButton>(previous).onPressed, isNull);
      for (var i = 1; i <= 4; i++) {
        expect(tester.widget<IconButton>(next).onPressed, isNotNull);
        await tester.ensureVisible(next);
        await tester.pump();
        await tester.tap(next);
        await pumpAndSettleWithAsync(tester);
        expect(find.text('Work ${i * 10}'), findsOneWidget);
        expect(find.text('Work ${i * 10 - 1}'), findsNothing);
        final firstMarker = find.byKey(
          ValueKey('my-history-time-history-${i * 10}'),
        );
        final localizations = MaterialLocalizations.of(
          tester.element(firstMarker),
        );
        expect(
          find.text(localizations.formatShortDate(playbackDate)),
          findsOneWidget,
        );
        final lastMarker = find.byKey(
          ValueKey('my-history-time-history-${i == 4 ? 42 : i * 10 + 9}'),
        );
        expect(
          find.descendant(of: lastMarker, matching: find.byType(ColoredBox)),
          findsNothing,
        );
      }
      expect(rows, findsNWidgets(3));
      expect(find.text('Work 42'), findsOneWidget);
      expect(tester.widget<IconButton>(next).onPressed, isNull);

      await tester.ensureVisible(previous);
      await tester.pump();
      await tester.tap(previous);
      await pumpAndSettleWithAsync(tester);
      expect(rows, findsNWidgets(10));
      expect(find.text('Work 30'), findsOneWidget);
      expect(find.text('Work 40'), findsNothing);
    },
  );

  testWidgets(
    'tapping the history page number jumps past unloaded pages',
    (tester) async {
      final repository = _ListeningRepository.withHistory(103);
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const MyPage(tabIndex: 3),
          overrides: [
            listeningActivityServiceProvider.overrideWithValue(activity),
          ],
        ),
      );
      await pumpAndSettleWithAsync(tester);

      final pageNumber = find.widgetWithText(TextButton, '1');
      await tester.ensureVisible(pageNumber);
      await tester.pump();
      await tester.tap(pageNumber);
      await pumpAndSettleWithAsync(tester);

      final i18n = fixture.languageProvider;
      final field = find.byType(TextFormField);
      final panel = find.byType(AppEditPanelForm);
      expect(panel, findsOneWidget);
      final editor = tester.widget<EditableText>(find.byType(EditableText));
      expect(editor.focusNode.hasFocus, isTrue);
      expect(editor.controller.text, isEmpty);
      expect(
        find.text(i18n.tr('my_history_page_number', {'max': 11})),
        findsOneWidget,
      );
      await tester.enterText(field, '12');
      await tester.tap(
        find.descendant(
          of: panel,
          matching: find.widgetWithText(FilledButton, i18n.tr('confirm')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(i18n.tr('my_history_invalid_page')), findsOneWidget);
      expect(pageNumber, findsOneWidget);

      await tester.enterText(field, '11');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await pumpAndSettleWithAsync(tester);
      expect(field, findsNothing);
      expect(find.widgetWithText(TextButton, '11'), findsOneWidget);
      expect(find.byType(FileTreeRow), findsNWidgets(3));
      expect(find.text('Work 100'), findsOneWidget);
      expect(find.text('Work 102'), findsOneWidget);
      expect(find.text('Work 99'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'history offers local work actions and deletes only the history entry',
    (tester) async {
      setTestViewport(tester, const Size(960, 1200));
      final store = TestCollectionStore();
      addTearDown(store.dispose);
      final track = testMusicTrack(
        path: '/library/album/song.mp3',
        name: 'Song',
        groupKey: '/library/album',
        groupTitle: 'Album',
      );
      final repository = _ListeningRepository()
        ..history = [ListeningHistoryEntry(workKey: 'album', track: track)];
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => track,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      fixture.runtimeGraph.library.addWatchedFolder(track.groupKey, notify: false);
      fixture.runtimeGraph.library.addTracks([track], persist: false);
      await tester.pumpWidget(fixture.build(
        const MyPage(tabIndex: 3),
        overrides: [
          collectionStoreProvider.overrideWithValue(store),
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      ));
      await pumpAndSettleWithAsync(tester);
      final card = find.byKey(const ValueKey('my-history-card-album'));
      await tester.ensureVisible(card);
      final tr = fixture.languageProvider.tr;
      Future<void> openHistoryMenu() async {
        await tester.tap(
          card,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await pumpAndSettleWithAsync(tester);
        expect(find.text(tr('my_history_delete')), findsOneWidget);
        expect(find.text(tr('pin_to_top')), findsNothing);
        expect(find.text(tr('unpin_from_top')), findsNothing);
      }

      await openHistoryMenu();
      for (final key in [
        'play', 'collection_add_playlist', 'append_playback_queue',
        'collection_choose', 'work_review_action',
        'open_containing_folder', 'audio_detail_edit_info', 'batch_metadata',
        'my_history_delete',
      ]) {
        expect(find.text(tr(key)), findsOneWidget, reason: key);
      }
      expect(find.text(tr('select_multiple')), findsNothing);
      expect(find.text(tr('remove')), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await pumpAndSettleWithAsync(tester);
      await fixture.settingsRepository.toggleLibraryPathsPinned([track.groupKey]);
      await pumpAndSettleWithAsync(tester);
      await openHistoryMenu();
      await tester.tap(find.text(tr('my_history_delete')));
      await pumpAndSettleWithAsync(tester);
      expect(repository.history, isEmpty);
      expect(fixture.runtimeGraph.library.trackByPath(track.path), isNotNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'history swipe or context menu deletes immediately and supports undo',
    (tester) async {
      final repository = _ListeningRepository.withHistory(
        11,
        newestPlayback: DateTime(2026, 12, 11, 13),
      );
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final online = _InterestController(createTestAsmrServices());
      addTearDown(online.dispose);
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const MyPage(tabIndex: 3),
          overrides: [
            listeningActivityServiceProvider.overrideWithValue(activity),
            asmrLibraryControllerProvider.overrideWithValue(online),
            asmrPlaybackCoordinatorProvider.overrideWithValue(
              AsmrPlaybackCoordinator(source: online, launcher: fixture.playback),
            ),
          ],
        ),
      );
      await pumpAndSettleWithAsync(tester);

      final next = find.widgetWithIcon(IconButton, Icons.chevron_right_rounded);
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await pumpAndSettleWithAsync(tester);
      final entry = find.byKey(const ValueKey('my-history-card-history-10'));
      final marker = find.byKey(const ValueKey('my-history-time-history-10'));
      await tester.ensureVisible(entry);
      await tester.pump();
      expect(find.byType(FileTreeRow), findsOneWidget);

      final i18n = fixture.languageProvider;
      final delete = i18n.tr('my_history_delete');
      final isWindows =
          Theme.of(tester.element(entry)).platform == TargetPlatform.windows;
      final deleteAction = isWindows
          ? find.text(delete)
          : find.byTooltip(delete);
      if (isWindows) {
        await tester.tap(
          entry,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
      } else {
        expect(deleteAction, findsNothing);
        await tester.drag(entry, const Offset(-140, 0));
      }
      await tester.pumpAndSettle();
      expect(deleteAction, findsOneWidget);
      if (isWindows) {
        for (final key in [
          'play',
          'collection_add_playlist',
          'append_playback_queue',
          'work_review_action',
        ]) {
          expect(find.text(i18n.tr(key)), findsOneWidget, reason: key);
        }
        expect(find.text(i18n.tr('audio_detail_edit_info')), findsNothing);
        expect(find.text(i18n.tr('open_containing_folder')), findsNothing);
      }
      expect(repository.history, hasLength(11));

      await tester.tap(deleteAction);
      await pumpUntilUiIdle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await pumpAndSettleWithAsync(tester);
      expect(find.byKey(const ValueKey('app_dialog_surface')), findsNothing);
      expect(find.text(i18n.tr('my_history_deleted')), findsOneWidget);
      expect(entry, findsNothing);
      expect(marker, findsNothing);
      expect(
        repository.history.map((entry) => entry.workKey),
        isNot(contains('history-10')),
      );
      expect(find.text('Work 0'), findsOneWidget);
      expect(find.byType(FileTreeRow), findsNWidgets(10));
      expect(next, findsNothing);

      await tester.tap(find.textContaining(i18n.tr('undo')));
      await pumpAndSettleWithAsync(tester);
      expect(repository.history.last.workKey, 'history-10');
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await pumpAndSettleWithAsync(tester);
      expect(entry, findsOneWidget);
      expect(marker, findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets('first taste projections wait for scrolling to finish', (
    tester,
  ) async {
    final controller = _InterestController(createTestAsmrServices());
    final container = ProviderContainer(
      overrides: [asmrLibraryControllerProvider.overrideWithValue(controller)],
    );
    addTearDown(controller.dispose);
    addTearDown(container.dispose);
    final interaction = UiInteractionCoordinator.instance;
    final drag = Object();
    addTearDown(() => interaction.cancelInteraction(drag));
    interaction.beginInteraction(drag);
    container.listen(asmrTagInterestsProvider, (_, _) {});
    container.listen(asmrVoiceActorInterestsProvider, (_, _) {});
    await tester.pump();
    expect(controller.interestReads, 0);
    expect(controller.voiceInterestReads, 0);
    interaction.cancelInteraction(drag);
    await pumpUntilUiIdle(tester);
    expect(controller.interestReads, greaterThan(0));
    expect(controller.voiceInterestReads, greaterThan(0));
    expect(container.read(asmrTagInterestsProvider).hasValue, isTrue);
    expect(container.read(asmrVoiceActorInterestsProvider).hasValue, isTrue);
  });

  test(
    'interest providers stay loading until initialization publishes real content',
    () async {
      final controller = _PendingInterestController(createTestAsmrServices());
      final container = ProviderContainer(
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      );
      addTearDown(controller.dispose);
      addTearDown(container.dispose);
      final published = <List<AsmrTagInterest>>[];
      container.listen(asmrTagInterestsProvider, (_, next) {
        if (next.hasValue) published.add(next.requireValue);
      });
      await Future<void>.delayed(Duration.zero);
      UiInteractionCoordinator.instance.flushPendingCommitsForTest();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(asmrTagInterestsProvider).isLoading, isTrue);
      expect(published, isEmpty);
      controller.ready.complete();
      await Future<void>.delayed(Duration.zero);
      UiInteractionCoordinator.instance.flushPendingCommitsForTest();
      await Future<void>.delayed(Duration.zero);
      expect(published.single.single.tag.name, 'Sleep');
    },
  );

  test('My and settings always follow the playlist in navigation', () {
    for (final local in [false, true]) {
      for (final remote in [false, true]) {
        final destinations = resolveMainDestinations(
          showLocalLibrary: local,
          showAsmrOne: remote,
        );
        expect(destinations.length, 3 + (local ? 1 : 0) + (remote ? 1 : 0));
        expect(
          destinations.skip(destinations.length - 3).map((item) => item.type),
          [
            MainDestinationType.playlist,
            MainDestinationType.my,
            MainDestinationType.settings,
          ],
        );
        expect(destinations[destinations.length - 2].labelKey, 'nav_my');
        expect(destinations.last.labelKey, 'nav_settings');
        expect(destinations.last.selectedIcon, Icons.settings_rounded);
      }
    }
  });

  test('daily columns fill missing dates without inferring listening', () {
    final periods = aggregateListeningPeriods(
      [
        ListeningDay(
          date: DateTime(2026, 10, 20),
          duration: const Duration(minutes: 30),
        ),
        ListeningDay(
          date: DateTime(2026, 10, 22),
          duration: const Duration(minutes: 10),
        ),
      ],
      ListeningInterval.day,
      now: DateTime(2026, 10, 23),
    );
    expect(periods.length, 30);
    expect(periods.last.start, DateTime(2026, 10, 23));
    expect(periods.last.duration, Duration.zero);
    expect(
      periods.firstWhere((p) => p.start == DateTime(2026, 10, 21)).duration,
      Duration.zero,
    );
    expect(
      periods.fold<Duration>(Duration.zero, (sum, p) => sum + p.duration),
      const Duration(minutes: 40),
    );
  });

  test('weeks start Monday and group Sunday across year boundary', () {
    final periods = aggregateListeningPeriods(
      [
        ListeningDay(
          date: DateTime(2025, 12, 29),
          duration: const Duration(minutes: 4),
        ),
        ListeningDay(
          date: DateTime(2026, 1, 4),
          duration: const Duration(minutes: 6),
        ),
        ListeningDay(
          date: DateTime(2026, 1, 5),
          duration: const Duration(minutes: 7),
        ),
      ],
      ListeningInterval.week,
      now: DateTime(2026, 1, 5),
    );
    expect(periods[periods.length - 2].start, DateTime(2025, 12, 29));
    expect(periods[periods.length - 2].duration, const Duration(minutes: 10));
    expect(periods.last.duration, const Duration(minutes: 7));
    expect(
      periods.every((period) => period.start.weekday == DateTime.monday),
      isTrue,
    );
  });

  test('month quarter and year use natural calendar boundaries', () {
    final days = [
      ListeningDay(
        date: DateTime(2025, 12, 31),
        duration: const Duration(minutes: 1),
      ),
      ListeningDay(date: DateTime(2026), duration: const Duration(minutes: 2)),
      ListeningDay(
        date: DateTime(2026, 3, 31),
        duration: const Duration(minutes: 3),
      ),
      ListeningDay(
        date: DateTime(2026, 4),
        duration: const Duration(minutes: 4),
      ),
    ];
    final quarters = aggregateListeningPeriods(
      days,
      ListeningInterval.quarter,
      now: DateTime(2026, 4),
    );
    expect(quarters.last.start, DateTime(2026, 4));
    expect(quarters[quarters.length - 2].duration, const Duration(minutes: 5));
    final months = aggregateListeningPeriods(
      days,
      ListeningInterval.month,
      now: DateTime(2026, 4),
    );
    expect(
      months.firstWhere((p) => p.start == DateTime(2026, 2)).duration,
      Duration.zero,
    );
    final years = aggregateListeningPeriods(
      days,
      ListeningInterval.year,
      now: DateTime(2026, 4),
    );
    expect(years.last.duration, const Duration(minutes: 9));
    expect(years[years.length - 2].duration, const Duration(minutes: 1));
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'history defers cold folder artwork until scrolling stops on $platform',
      (tester) async {
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('my_history_download_cover_'),
        ))!;
        // Decoded files may remain mapped while the Windows test engine lives.
        final cover = File('assets/icons/app_mark_light.png').absolute;
        releaseRetainedCoverImagesForPath(cover.path);
        addTearDown(() => releaseRetainedCoverImagesForPath(cover.path));
        final work = cover.parent;
        final track = MusicTrack(
          path: '${work.path}/chapter.m4a',
          displayName: 'Downloaded chapter',
          groupKey: work.path,
          groupTitle: 'Downloaded Japanese ASMR work',
          groupSubtitle: 'RJ123456',
          isSingle: false,
        );
        final catalog = LibraryService()
          ..addWatchedFolder(work.path)
          ..library.add(track);
        final cache = (await tester.runAsync(() async {
          final cache = CoverArtworkCacheService(
            libraryService: catalog,
            fileCacheGateway: _HistoryCoverGateway(),
            persistentDirectory: () async =>
                Directory('${directory.path}/artwork'),
            temporaryDirectory: () async => directory,
            filesystemImageScanner: (_, recursive) async =>
                recursive ? [cover.path] : [],
          );
          // The library/detail pages already found the downloaded work artwork.
          expect(await cache.futureForFolder(work.path), cover.path);
          return cache;
        }))!;
        expect(cache.resolvedForTrack(track), isNull);
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: cache,
        );
        addTearDown(() => directory.delete(recursive: true));
        addTearDown(catalog.dispose);
        addTearDown(fixture.dispose);
        fixture.libraryService.addWatchedFolder(work.path);
        fixture.libraryService.library.add(track);
        setTestViewport(tester, const Size(960, 400));
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              listeningActivityProvider.overrideWith(
                (ref) => Stream.value(
                  ListeningActivityView(
                    history: [
                      ListeningHistoryEntry(
                        workKey: 'rj:RJ123456',
                        track: track,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
        await pumpAndSettleWithAsync(tester);
        final card = find.byKey(const ValueKey('my-history-card-rj:RJ123456'));
        expect(card, findsOneWidget);
        expect(tester.getTopLeft(card).dy, greaterThan(400));
        final artwork = find.descendant(
          of: card,
          matching: find.byType(LocalCoverImage),
        );
        expect(artwork, findsOneWidget);
        final image = tester.widget<LocalCoverImage>(artwork);
        expect(image.path, cover.path);
        final provider = resizeFileImageIfNeeded(
          path: cover.path,
          cacheWidth: image.cacheWidth,
        );
        final key = await provider.obtainKey(ImageConfiguration.empty);
        addTearDown(provider.evict);
        final images = PaintingBinding.instance.imageCache;
        expect(images.statusForKey(key).untracked, isTrue);
        final position = Scrollable.of(tester.element(card)).position;
        unawaited(
          position.animateTo(
            position.maxScrollExtent,
            duration: const Duration(milliseconds: 600),
            curve: Curves.linear,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        await tester.pump();
        expect(tester.getBottomLeft(card).dy, lessThan(400));
        expect(position.isScrollingNotifier.value, isTrue);
        expect(images.statusForKey(key).untracked, isTrue);
        expect(cache.cachedFutureForPlaybackTrack(track), isNull);
        await tester.pumpAndSettle();
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        await pumpUntilFound(
          tester,
          find.descendant(
            of: find.byWidgetPredicate(
              (widget) => widget is Image && widget.image == provider,
            ),
            matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image != null,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(await cache.cachedFutureForPlaybackTrack(track), cover.path);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(cache.dispose);
        await tester.pump();
      },
    );

    for (final reducedMotion in [false, true]) {
      testWidgets(
        'interest tabs crossfade for 300ms with reduced motion $reducedMotion on $platform',
        (tester) async {
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _InterestController(createTestAsmrServices());
          controller.voices.learned[controller.voices.resolve('Voice')] = 10;
          controller.circles.learned[controller.circles.resolve('Circle')] = 10;
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          setTestViewport(tester, const Size(960, 1400));
          await tester.pumpWidget(
            fixture.build(
              MediaQuery(
                data: MediaQueryData.fromView(
                  tester.view,
                ).copyWith(disableAnimations: reducedMotion),
                child: Theme(
                  data: ThemeData(platform: platform),
                  child: const MyPage(tabIndex: 3),
                ),
              ),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
                listeningActivityProvider.overrideWith(
                  (ref) => Stream.value(const ListeningActivityView()),
                ),
              ],
            ),
          );
          await pumpAndSettleWithAsync(tester);
          final voicesTab = find.byKey(
            const ValueKey('my-interest-tab-voices'),
          );
          await tester.ensureVisible(voicesTab);
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);
          final transition = find.byKey(
            const ValueKey('my-interest-transition'),
          );
          Finder panel(MyInterestType type) => find.descendant(
            of: transition,
            matching: find.byKey(ValueKey(type)),
          );
          double opacity(MyInterestType type) => tester
              .widget<FadeTransition>(
                find
                    .ancestor(
                      of: panel(type),
                      matching: find.byType(FadeTransition),
                    )
                    .first,
              )
              .opacity
              .value;
          await tester.tap(voicesTab);
          await tester.pump();
          expect(
            tester.widget<AnimatedSwitcher>(transition).duration,
            reducedMotion ? Duration.zero : kAppFadeDuration,
          );
          if (!reducedMotion) {
            expect(opacity(MyInterestType.tags), 1);
            expect(opacity(MyInterestType.voiceActors), 0);
            expect(
              find.ancestor(
                of: panel(MyInterestType.tags),
                matching: find.byWidgetPredicate(
                  (widget) => widget is IgnorePointer && widget.ignoring,
                ),
              ),
              findsWidgets,
            );
            final halfFade = kAppFadeDuration ~/ 2;
            await tester.pump(halfFade);
            expect(opacity(MyInterestType.tags), closeTo(.5, .05));
            expect(opacity(MyInterestType.voiceActors), closeTo(.5, .05));
            await tester.pump(
              kAppFadeDuration - halfFade - const Duration(milliseconds: 1),
            );
            expect(panel(MyInterestType.tags), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 1));
            expect(opacity(MyInterestType.tags), closeTo(0, .001));
            expect(opacity(MyInterestType.voiceActors), closeTo(1, .001));
          }
          await tester.pump(const Duration(milliseconds: 16));
          expect(panel(MyInterestType.tags), findsNothing);
          expect(opacity(MyInterestType.voiceActors), 1);
          await tester.tap(
            find.byKey(const ValueKey('my-interest-tab-circles')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          await tester.tap(find.byKey(const ValueKey('my-interest-tab-tags')));
          await tester.pumpAndSettle();
          expect(panel(MyInterestType.tags), findsOneWidget);
          expect(panel(MyInterestType.voiceActors), findsNothing);
          expect(panel(MyInterestType.circles), findsNothing);
          expect(opacity(MyInterestType.tags), 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
    testWidgets(
      'activity updates after scrolling rebuild only dependent My sections on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices());
        final updates = StreamController<ListeningActivityView>();
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        addTearDown(updates.close);
        setTestViewport(tester, const Size(390, 700));
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              listeningActivityProvider.overrideWith(
                (ref) => interactionDeferredValueStream(
                  updates.stream,
                  structural: true,
                ),
              ),
            ],
          ),
        );
        updates.add(const ListeningActivityView());
        await pumpAndSettleWithAsync(tester);
        final view = ListeningActivityView(
          days: [
            ListeningDay(
              date: DateTime.now(),
              duration: const Duration(minutes: 10),
            ),
          ],
          history: [
            ListeningHistoryEntry(
              workKey: 'updated',
              track: MusicTrack(
                path: 'https://example.com/updated.mp3',
                displayName: 'Updated track',
                groupKey: 'updated',
                groupTitle: 'Updated work',
                groupSubtitle: '',
                isSingle: false,
                remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
                remoteMetadata: const {'title': 'Updated work'},
              ),
            ),
          ],
        );
        final root = tester.element(find.byType(MyPage));
        var rootBuilds = 0;
        final previousRebuildHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousRebuildHook?.call(element, builtOnce);
          if (identical(element, root)) rootBuilds++;
        };
        try {
          final list = find.byWidgetPredicate(
            (widget) =>
                widget is ListView && widget.scrollDirection == Axis.vertical,
          );
          final gesture = await tester.startGesture(tester.getCenter(list));
          await gesture.moveBy(const Offset(0, -40));
          await tester.pump(const Duration(milliseconds: 16));
          updates.add(view);
          await tester.pump();
          expect(
            tester
                .widget<ListeningTimeChart>(find.byType(ListeningTimeChart))
                .days,
            isEmpty,
          );
          await gesture.up();
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);
          expect(
            tester
                .widget<ListeningTimeChart>(find.byType(ListeningTimeChart))
                .days,
            same(view.days),
          );
          expect(find.text('Updated work'), findsOneWidget);
          expect(rootBuilds, 0);
        } finally {
          debugOnRebuildDirtyWidget = previousRebuildHook;
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'vertical round trips retain chart and history state on $platform',
      (tester) async {
        final activity = ListeningActivityService(
          repository: _ListeningRepository.withHistory(20),
          readUsage: () async => const [],
          acknowledgeUsage: (_) async {},
          resolveTrack: (_) => null,
          recordInterests:
              ({required batchId, required contributions}) async {},
        );
        final fixture = AppRuntimeWidgetTestFixture(
          listeningActivity: activity,
        );
        final controller = _InterestController(createTestAsmrServices());
        for (var i = 0; i < 30; i++) {
          controller.state.learned[controller.state.resolve('Interest $i')] =
              i + 1;
          controller.voices.learned[controller.voices.resolve('Voice $i')] =
              i + 1;
        }
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        setTestViewport(tester, const Size(360, 400));
        final days = _CountingListeningDays(
          List.generate(
            3650,
            (i) => ListeningDay(
              date: DateTime(2026, 10, 24 - i),
              duration: const Duration(minutes: 5),
            ),
          ),
        );
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              listeningActivityServiceProvider.overrideWithValue(activity),
              listeningActivityProvider.overrideWith(
                (ref) => activity.states.map(
                  (view) => ListeningActivityView(
                    days: days,
                    history: view.history,
                    historyPage: view.historyPage,
                    hasMoreHistory: view.hasMoreHistory,
                  ),
                ),
              ),
            ],
          ),
        );
        await pumpAndSettleWithAsync(tester);
        final chart = tester.state(find.byType(ListeningTimeChart));
        final vertical = find.byWidgetPredicate(
          (widget) =>
              widget is ListView && widget.scrollDirection == Axis.vertical,
        );
        final scroll = tester.widget<ListView>(vertical).controller!;
        final capsule = find.byType(HeaderTopCapsule);
        final capsuleTop = tester.getTopLeft(capsule).dy;
        scroll.jumpTo(24);
        await tester.pump();
        expect(
          tester.getTopLeft(capsule).dy,
          inExclusiveRange(capsuleTop - 24, capsuleTop),
        );
        scroll.jumpTo(0);
        await tester.pump();
        expect(tester.getTopLeft(capsule).dy, capsuleTop);
        final week = find.widgetWithText(
          ChoiceChip,
          fixture.languageProvider.tr('my_interval_week'),
        );
        await tester.tap(week);
        await tester.pumpAndSettle();
        days.reads = 0;
        scroll.jumpTo(240);
        await pumpAndSettleWithAsync(tester);
        expect(capsule.hitTestable(), findsNothing);
        // Hold the scroll interaction while the taste sections first enter.
        final interaction = UiInteractionCoordinator.instance;
        final drag = Object();
        interaction.beginInteraction(drag);
        addTearDown(() => interaction.cancelInteraction(drag));
        final tagReads = controller.interestReads;
        final voiceReads = controller.voiceInterestReads;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        for (var i = 0; i < 20; i++) {
          controller.notifyListeners();
        }
        await tester.pump();
        expect(controller.interestReads, tagReads);
        expect(controller.voiceInterestReads, voiceReads);
        interaction.cancelInteraction(drag);
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        final nextPage = find.byTooltip('Next page');
        await tester.ensureVisible(nextPage);
        await tester.tap(nextPage);
        await pumpAndSettleWithAsync(tester);
        final secondPage = find.byKey(
          const ValueKey('my-history-card-history-10'),
        );
        expect(secondPage.hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('my-history-card-history-0')),
          findsNothing,
        );

        final settledTagReads = controller.interestReads;
        final settledVoiceReads = controller.voiceInterestReads;
        for (var i = 0; i < 3; i++) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          scroll.jumpTo(0);
          await pumpAndSettleWithAsync(tester);
        }
        expect(tester.state(find.byType(ListeningTimeChart)), same(chart));
        expect(tester.widget<ChoiceChip>(week).selected, isTrue);
        expect(secondPage, findsOneWidget);
        expect(
          find.byKey(const ValueKey('my-history-card-history-0')),
          findsNothing,
        );
        expect(controller.interestReads, settledTagReads);
        expect(controller.voiceInterestReads, settledVoiceReads);
        expect(days.reads, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'My refresh and interest sorting wait until navigation ends on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices());
        final repository = _ListeningRepository();
        var usageReads = 0;
        final activity = ListeningActivityService(
          repository: repository,
          readUsage: () async {
            usageReads++;
            return const [];
          },
          acknowledgeUsage: (_) async {},
          resolveTrack: (_) => null,
          recordInterests:
              ({required batchId, required contributions}) async {},
        );
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        final interaction = UiInteractionCoordinator.instance;
        final motion = Object();
        addTearDown(() => interaction.cancelNavigation(motion));
        interaction.beginNavigation(motion);
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              listeningActivityServiceProvider.overrideWithValue(activity),
            ],
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(usageReads, 0);
        expect(find.byKey(const ValueKey('my-page-skeleton')), findsOneWidget);
        interaction.cancelNavigation(motion);
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(usageReads, 1);
        final chart = tester.widget<ListeningTimeChart>(
          find.byType(ListeningTimeChart),
        );
        expect(chart.days, isEmpty);
        controller.interestReads = 0;
        interaction.beginNavigation(motion);
        for (var i = 0; i < 20; i++) {
          controller.notifyListeners();
        }
        repository.days = [
          ListeningDay(
            date: DateTime.now(),
            duration: const Duration(minutes: 3),
          ),
        ];
        await activity.refresh();
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.interestReads, 0);
        expect(
          tester.widget<ListeningTimeChart>(find.byType(ListeningTimeChart)),
          same(chart),
        );
        interaction.cancelNavigation(motion);
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(controller.interestReads, 1);
        expect(
          tester
              .widget<ListeningTimeChart>(find.byType(ListeningTimeChart))
              .days
              .single
              .duration,
          const Duration(minutes: 3),
        );
        final readsBeforeStyleChange = usageReads;
        await tester.tap(find.byKey(const ValueKey('listening-style-heatmap')));
        await pumpAndSettleWithAsync(tester);
        expect(
          fixture.settings.listeningChartStyle,
          ListeningChartStyle.heatmap,
        );
        expect(
          find.byKey(const ValueKey('listening-chart-heatmap')),
          findsOneWidget,
        );
        expect(usageReads, readsBeforeStyleChange);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        final disposing = activity.dispose();
        await tester.pump();
        await disposing;
      },
    );

    for (final style in ListeningChartStyle.values) {
      for (final reducedMotion in [false, true]) {
        testWidgets(
          'My skeleton matches sections and resolves on $platform, reduced motion $reducedMotion, style $style',
          (tester) async {
            final fixture = AppRuntimeWidgetTestFixture(
              configureSettingsRepository: (settings) {
                settings.listeningChartStyle = style;
                settings.syncSlice();
              },
            );
            final activity = StreamController<ListeningActivityView>();
            addTearDown(fixture.dispose);
            addTearDown(activity.close);
            tester.view.physicalSize = Size(
              platform == TargetPlatform.android ? 390 : 960,
              900,
            );
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await tester.pumpWidget(
              fixture.build(
                Theme(
                  data: ThemeData(platform: platform),
                  child: Builder(
                    builder: (context) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        disableAnimations: reducedMotion,
                        textScaler: TextScaler.linear(reducedMotion ? 1.6 : 1),
                      ),
                      child: const MyPage(tabIndex: 3),
                    ),
                  ),
                ),
                overrides: [
                  listeningActivityProvider.overrideWith(
                    (ref) => activity.stream,
                  ),
                ],
              ),
            );
            await tester.pump(const Duration(milliseconds: 400));
            final skeleton = find.byKey(const ValueKey('my-page-skeleton'));
            expect(skeleton, findsOneWidget);
            expect(
              find.byKey(ValueKey('listening-chart-${style.name}')),
              findsOneWidget,
            );
            expect(find.byType(TopPageHeader), findsOneWidget);
            expect(find.byType(CircularProgressIndicator), findsNothing);
            expect(
              find.text(fixture.languageProvider.tr('my_no_history')),
              findsNothing,
            );
            final history = find.byKey(const ValueKey('my-skeleton-history'));
            final rows = tester.widget<FileTreeSkeleton>(history);
            expect(
              find.descendant(
                of: skeleton,
                matching: find.byType(ShimmerLoader),
              ),
              findsNothing,
            );
            expect(rows.rowHeight, greaterThanOrEqualTo(52));
            expect(
              tester.getSize(history).height,
              closeTo(rows.rowHeight * 3, .1),
            );
            final interestCard = find.ancestor(
              of: find.byKey(
                ValueKey(
                  'my-section-header-${fixture.languageProvider.tr('my_interests')}',
                ),
              ),
              matching: find.byType(Card),
            );
            final interestShimmers = tester
                .widgetList<ShimmerContainer>(
                  find.descendant(
                    of: interestCard,
                    matching: find.byType(ShimmerContainer),
                  ),
                )
                .toList();
            expect(interestShimmers, hasLength(2));
            expect(interestShimmers.last.width, 120);
            expect(interestShimmers.last.height, 32);
            expect(interestShimmers.last.borderRadius, 8);
            final timeHeader = find.byKey(
              ValueKey(
                'my-section-header-${fixture.languageProvider.tr('my_listening_time')}',
              ),
            );
            final timeHeaderBounds = tester.getRect(timeHeader);
            final skeletonTimeBounds = tester.getRect(
              find.ancestor(of: timeHeader, matching: find.byType(Card)),
            );
            for (final card in tester.widgetList<Card>(
              find.descendant(of: skeleton, matching: find.byType(Card)),
            )) {
              expect(card.shape, isNull);
              expect(card.color, isNull);
            }
            final verticalScroll = find.descendant(
              of: skeleton,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Scrollable && widget.axis == Axis.vertical,
              ),
            );
            final skeletonPosition = tester
                .state<ScrollableState>(verticalScroll)
                .position;
            expect(skeletonPosition.physics.allowUserScrolling, isFalse);
            await tester.dragFrom(
              tester.getCenter(skeleton),
              const Offset(0, -250),
            );
            await tester.pump(const Duration(milliseconds: 300));
            expect(skeletonPosition.pixels, 0);
            activity.add(
              ListeningActivityView(
                days: [
                  ListeningDay(
                    date: DateTime.now(),
                    duration: const Duration(minutes: 5, seconds: 38),
                  ),
                ],
              ),
            );
            if (!reducedMotion) {
              final content = find.byKey(const ValueKey('deferred_content'));
              for (
                var frame = 0;
                frame < 10 && content.evaluate().isEmpty;
                frame++
              ) {
                await tester.pump();
              }
              expect(content, findsOneWidget);
              await tester.pump();
              final skeletonFade = find
                  .ancestor(of: skeleton, matching: find.byType(FadeTransition))
                  .first;
              final contentFade = find
                  .ancestor(of: content, matching: find.byType(FadeTransition))
                  .first;
              expect(
                tester.widget<FadeTransition>(skeletonFade).opacity.value,
                1,
              );
              expect(
                tester.widget<FadeTransition>(contentFade).opacity.value,
                0,
              );
              final halfTransition = kPlaceholderContentTransitionDuration ~/ 2;
              await tester.pump(halfTransition);
              expect(
                tester.widget<FadeTransition>(skeletonFade).opacity.value,
                closeTo(1 - kAppSpringCurve.transform(0.5), 0.001),
              );
              expect(
                tester.widget<FadeTransition>(contentFade).opacity.value,
                closeTo(kAppSpringCurve.transform(0.5), 0.001),
              );
              await tester.pump(
                kPlaceholderContentTransitionDuration -
                    halfTransition -
                    const Duration(milliseconds: 1),
              );
              expect(skeleton, findsOneWidget);
              expect(
                tester.widget<FadeTransition>(skeletonFade).opacity.value,
                greaterThan(0),
              );
              await tester.pump(const Duration(milliseconds: 1));
              expect(
                tester.widget<FadeTransition>(skeletonFade).opacity.value,
                closeTo(0, 0.000001),
              );
              // Give the ticker's floating-point endpoint its final microsecond.
              await tester.pump(const Duration(microseconds: 1));
              expect(skeleton, findsNothing);
            }
            await pumpAndSettleWithAsync(tester);
            expect(skeleton, findsNothing);
            expect(find.byType(ListeningTimeChart), findsOneWidget);
            expect(
              tester
                  .widget<ListeningTimeChart>(find.byType(ListeningTimeChart))
                  .style,
              style,
            );
            expect(
              find.text(fixture.languageProvider.tr('my_no_history')),
              findsOneWidget,
            );
            expect(
              tester.getRect(timeHeader).topLeft,
              timeHeaderBounds.topLeft,
            );
            expect(tester.getRect(timeHeader).width, timeHeaderBounds.width);
            expect(
              tester.getRect(
                find.ancestor(of: timeHeader, matching: find.byType(Card)),
              ),
              skeletonTimeBounds,
            );
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
          },
        );
      }
    }

    testWidgets(
      'My initial load error leaves the skeleton and can recover on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final activity = StreamController<ListeningActivityView>();
        addTearDown(fixture.dispose);
        addTearDown(activity.close);
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              listeningActivityProvider.overrideWith((ref) => activity.stream),
            ],
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        activity.addError(StateError('initial read failed'));
        await pumpAndSettleWithAsync(tester);
        expect(find.byKey(const ValueKey('my-page-skeleton')), findsNothing);
        expect(
          find.text(fixture.languageProvider.tr('my_retry')),
          findsWidgets,
        );
        final feedback = find.byType(AppFeedbackSurface);
        expect(feedback, findsOneWidget);
        expect(tester.getTopLeft(feedback).dy, lessThan(100));
        activity.add(const ListeningActivityView());
        await pumpAndSettleWithAsync(tester);
        expect(find.byType(ListeningTimeChart), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('my_retry')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'My shows only the twenty most listened interests on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices());
        for (var index = 0; index < 25; index++) {
          final key = controller.state.resolve('Tag $index');
          controller.state.setInterested(key, true);
          controller.state.learned[key] = index.toDouble();
        }
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        setTestViewport(tester, const Size(960, 1000));
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              listeningActivityProvider.overrideWith(
                (ref) => Stream.value(const ListeningActivityView()),
              ),
            ],
          ),
        );
        await pumpAndSettleWithAsync(tester);
        await tester.ensureVisible(
          find.text(fixture.languageProvider.tr('my_interests')),
        );
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        final chips = tester
            .widgetList<AppElementChip>(find.byType(AppElementChip))
            .toList();
        expect(chips, hasLength(20));
        expect(chips.first.label, 'Tag 24');
        expect(chips.last.label, 'Tag 5');
        expect(chips.every((chip) => chip.onPressed != null), isTrue);
        final chip = find.byKey(const ValueKey('my-interest-local:tag 24'));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('interest-loaded')),
            matching: find.byType(RawChip),
          ),
          findsNothing,
        );
        final wrap = tester.widget<Wrap>(
          find.ancestor(of: chip, matching: find.byType(Wrap)).first,
        );
        expect(wrap.spacing, 8);
        expect(wrap.runSpacing, 8);
        String? copied;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copied = (call.arguments as Map)['text'] as String;
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.tap(chip);
        await tester.pump();
        expect(copied, 'Tag 24');
        expect(
          find.text(
            fixture.languageProvider.tr('copied_to_clipboard', {
              'value': 'Tag 24',
            }),
          ),
          findsOneWidget,
        );
        final header = find.byKey(
          ValueKey(
            'my-section-header-${fixture.languageProvider.tr('my_interests')}',
          ),
        );
        expect(
          find.descendant(of: header, matching: find.byType(TextButton)),
          findsNWidgets(3),
        );
        expect(controller.interestTags, hasLength(20));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      'interest tabs share one card, show twenty voices and copy on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices());
        for (var index = 0; index < 25; index++) {
          final key = controller.voices.resolve('Voice $index');
          controller.voices.learned[key] = index.toDouble();
          controller.circles.learned[controller.circles.resolve(
            'Circle $index',
          )] = index
              .toDouble();
        }
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        tester.view.physicalSize = Size(
          platform == TargetPlatform.android ? 320 : 960,
          1400,
        );
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              listeningActivityProvider.overrideWith(
                (ref) => Stream.value(const ListeningActivityView()),
              ),
            ],
          ),
        );
        await pumpAndSettleWithAsync(tester);
        await tester.ensureVisible(
          find.text(fixture.languageProvider.tr('my_voice_interests')),
        );
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(
          find.byKey(const ValueKey('my-interest-local:sleep')),
          findsOneWidget,
        );
        final addInterest = find.widgetWithText(
          OutlinedButton,
          fixture.languageProvider.tr('my_add_interest_action'),
          skipOffstage: false,
        );
        final addExclusion = find.widgetWithText(
          OutlinedButton,
          fixture.languageProvider.tr('my_add_exclusion_action'),
          skipOffstage: false,
        );
        void expectActionsSideBySide() {
          expect(addInterest, findsOneWidget);
          expect(addExclusion, findsOneWidget);
          final interestBounds = tester.getRect(addInterest);
          final exclusionBounds = tester.getRect(addExclusion);
          expect(
            interestBounds.center.dy,
            closeTo(exclusionBounds.center.dy, .1),
          );
          expect(interestBounds.right, lessThan(exclusionBounds.left));
        }

        expectActionsSideBySide();
        final tagsTab = find.byKey(const ValueKey('my-interest-tab-tags'));
        final voicesTab = find.byKey(const ValueKey('my-interest-tab-voices'));
        expect(
          tester.element(
            find.ancestor(of: tagsTab, matching: find.byType(Card)).first,
          ),
          same(
            tester.element(
              find.ancestor(of: voicesTab, matching: find.byType(Card)).first,
            ),
          ),
        );
        await tester.tap(voicesTab);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('my-voice-interest-local:voice 24')),
          findsOneWidget,
        );
        expect(
          find.text(fixture.languageProvider.tr('my_no_voice_interests')),
          findsNothing,
        );
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        final chips = find.byWidgetPredicate(
          (widget) =>
              widget is AppElementChip &&
              (widget.key as ValueKey?)?.value.toString().startsWith(
                    'my-voice-interest-',
                  ) ==
                  true,
        );
        expect(chips, findsNWidgets(20));
        final first = find.byKey(
          const ValueKey('my-voice-interest-local:voice 24'),
        );
        expect(
          find.byKey(const ValueKey('my-voice-interest-local:voice 4')),
          findsNothing,
        );
        expectActionsSideBySide();
        for (final excluded in [false, true]) {
          final entry = excluded ? addExclusion : addInterest;
          await Scrollable.ensureVisible(tester.element(entry), alignment: 0.5);
          await tester.pumpAndSettle();
          final ink = find.descendant(
            of: entry,
            matching: find.bySubtype<InkWell>(skipOffstage: false),
            skipOffstage: false,
          );
          final dynamic inkController = Material.of(tester.element(ink));
          Iterable<InteractiveInkFeature> visibleInk() =>
              (inkController.debugInkFeatures as List<InkFeature>? ?? [])
                  .whereType<InteractiveInkFeature>()
                  .where((ink) => ink.color.a > 0);
          Iterable<InteractiveInkFeature> pressedRipple() =>
              visibleInk().where((ink) => ink is! InkHighlight);
          double buttonScale() => tester
              .widgetList<Transform>(
                find.ancestor(
                  of: entry,
                  matching: find.byType(Transform, skipOffstage: false),
                ),
              )
              .where((t) => !t.transformHitTests)
              .fold<double>(1.0, (scale, t) => scale * t.transform.entry(0, 0));
          final material = find
              .ancestor(
                of: ink,
                matching: find.byType(Material, skipOffstage: false),
              )
              .first;
          Color? background() => tester.widget<Material>(material).color;
          final restingBackground = background();
          final gesture = await tester.startGesture(tester.getCenter(entry));
          await tester.pumpAndSettle();
          expect(
            pressedRipple(),
            platform == TargetPlatform.android ? hasLength(1) : isEmpty,
          );
          expect(buttonScale(), platform == TargetPlatform.android ? 0.98 : 1);
          if (platform == TargetPlatform.windows) {
            expect(background(), isNot(restingBackground));
          }
          await gesture.up();
          expect(pressedRipple(), isEmpty);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 32));
          final editor = tester.widget<MyTagManagementPage>(
            find.byType(MyTagManagementPage),
          );
          expect(editor.type, MyInterestType.voiceActors);
          expect(editor.excluded, excluded);
          expect(visibleInk(), isEmpty);
          expect(buttonScale(), 1.0);
          expect(background(), restingBackground);
          await pumpAndSettleWithAsync(tester);
          await tester.pageBack();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 32));
          expect(visibleInk(), isEmpty);
          expect(buttonScale(), 1.0);
          expect(background(), restingBackground);
          await pumpAndSettleWithAsync(tester);
        }
        expect(chips, findsNWidgets(20));
        final chip = tester.widget<AppElementChip>(first);
        expect(chip.label, 'Voice 24');
        expect(chip.selected, isFalse);
        final wrap = tester.widget<Wrap>(
          find.ancestor(of: first, matching: find.byType(Wrap)).first,
        );
        expect(wrap.spacing, 8);
        expect(wrap.runSpacing, 8);
        String? copied;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copied = (call.arguments as Map)['text'] as String;
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.ensureVisible(first);
        await tester.tap(first);
        await tester.pump();
        expect(copied, 'Voice 24');
        expect(find.textContaining('（前'), findsNothing);
        await tester.ensureVisible(tagsTab);
        await tester.tap(tagsTab);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('my-interest-local:sleep')),
          findsOneWidget,
        );
        expect(
          find.text(fixture.languageProvider.tr('my_no_interests')),
          findsNothing,
        );
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(chips, findsNothing);
        expect(
          find.byKey(const ValueKey('my-interest-local:sleep')),
          findsOneWidget,
        );
        expectActionsSideBySide();
        final circlesTab = find.byKey(
          const ValueKey('my-interest-tab-circles'),
        );
        await tester.tap(circlesTab);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('my-circle-interest-local:circle 24')),
          findsOneWidget,
        );
        expect(
          find.text(fixture.languageProvider.tr('my_no_circle_interests')),
          findsNothing,
        );
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is AppElementChip &&
                (widget.key as ValueKey?)?.value.toString().startsWith(
                      'my-circle-interest-',
                    ) ==
                    true,
          ),
          findsNWidgets(20),
        );
        expect(
          find.byKey(const ValueKey('my-circle-interest-local:circle 24')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('my-circle-interest-local:circle 4')),
          findsNothing,
        );
        expectActionsSideBySide();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
    for (final type in [MyInterestType.voiceActors, MyInterestType.circles]) {
      testWidgets(
        '$type catalog keeps automatic names and saves only on confirmation on $platform',
        (tester) async {
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _InterestController(createTestAsmrServices());
          final preferences = type == MyInterestType.voiceActors
              ? controller.voices
              : controller.circles;
          final automatic = preferences.resolve('Frequent Voice');
          preferences.learned[automatic] = 60;
          for (var index = 0; index < 25; index++) {
            preferences.resolve('Other Voice $index');
          }
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            fixture.build(
              Theme(
                data: ThemeData(platform: platform),
                child: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            MyTagManagementPage(excluded: false, type: type),
                      ),
                    ),
                    child: const Text('Open voices'),
                  ),
                ),
              ),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await tester.tap(find.text('Open voices'));
          await tester.pumpAndSettle();
          final locked = tester.widget<AppElementChip>(
            find.byKey(ValueKey(automatic)),
          );
          expect(locked.selected, isTrue);
          expect(locked.onPressed, isNull);
          expect(
            find.byTooltip(fixture.languageProvider.tr(type.listenedKey)),
            findsOneWidget,
          );
          await tester.enterText(find.byType(TextField), 'Other Voice 24');
          await tester.pump();
          await tester.tap(find.byType(AppElementChip));
          await tester.pumpAndSettle();
          expect(controller.voiceSaves + controller.circleSaves, 0);
          expect(controller.manualInterestVoiceActorKeys, isEmpty);
          await tester.tap(find.byKey(const ValueKey('my_tags_confirm')));
          await tester.pumpAndSettle();
          expect(controller.voiceSaves + controller.circleSaves, 1);
          expect(preferences.manualInterests, {'local:other voice 24'});
          expect(find.byType(MyTagManagementPage), findsNothing);
          expect(controller.state.manualInterests, {'local:sleep'});
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );

      testWidgets(
        '$type unwanted selections confirm, retry and discard on $platform',
        (tester) async {
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _InterestController(createTestAsmrServices());
          final preferences = type == MyInterestType.voiceActors
              ? controller.voices
              : controller.circles;
          final key = preferences.resolve('Automatic creator');
          preferences.learned[key] = 60;
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            fixture.build(
              Theme(
                data: ThemeData(platform: platform),
                child: const MyPage(tabIndex: 3),
              ),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
                listeningActivityProvider.overrideWith(
                  (ref) => Stream.value(const ListeningActivityView()),
                ),
              ],
            ),
          );
          await pumpAndSettleWithAsync(tester);
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);
          final tab = find.byKey(
            ValueKey(
              'my-interest-tab-${type == MyInterestType.voiceActors ? 'voices' : 'circles'}',
            ),
          );
          await tester.ensureVisible(tab);
          await tester.pumpAndSettle();
          await tester.tap(tab);
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);
          Future<void> openExcluded() async {
            final button = find.text(
              fixture.languageProvider.tr('my_add_exclusion_action'),
            );
            await tester.ensureVisible(button);
            await tester.pumpAndSettle();
            await tester.tap(button);
            await pumpAndSettleWithAsync(tester);
            final page = tester.widget<MyTagManagementPage>(
              find.byType(MyTagManagementPage),
            );
            expect(page.type, type);
            expect(page.excluded, isTrue);
            await tester.enterText(find.byType(TextField), 'Automatic');
            await tester.pumpAndSettle();
          }

          await openExcluded();
          expect(
            tester
                .widget<AppElementChip>(find.byType(AppElementChip))
                .onPressed,
            isNotNull,
          );
          await tester.tap(find.byType(AppElementChip));
          await tester.pump();
          expect(preferences.excluded, isEmpty);
          controller.failCreatorSave = true;
          await tester.tap(find.byKey(const ValueKey('my_tags_confirm')));
          await tester.pumpAndSettle();
          expect(find.byType(MyTagManagementPage), findsOneWidget);
          expect(
            tester.widget<AppElementChip>(find.byType(AppElementChip)).selected,
            isTrue,
          );
          expect(preferences.excluded, isEmpty);
          controller.failCreatorSave = false;
          await tester.tap(find.byKey(const ValueKey('my_tags_confirm')));
          await pumpAndSettleWithAsync(tester);
          expect(preferences.excluded, {key});
          await openExcluded();
          expect(
            tester.widget<AppElementChip>(find.byType(AppElementChip)).selected,
            isTrue,
          );
          await tester.tap(find.byType(AppElementChip));
          await tester.pageBack();
          await pumpAndSettleWithAsync(tester);
          await tester.tap(
            find.text(fixture.languageProvider.tr('confirm')).last,
          );
          await pumpAndSettleWithAsync(tester);
          expect(preferences.excluded, {key});
          await openExcluded();
          await tester.tap(find.byType(AppElementChip));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('my_tags_confirm')));
          await pumpAndSettleWithAsync(tester);
          expect(preferences.excluded, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }
    for (final type in MyInterestType.values) {
      for (final excluded in [false, true]) {
        testWidgets(
          '$type chips keep draft positions and filter exclusions: $excluded on $platform',
          (tester) async {
            final fixture = AppRuntimeWidgetTestFixture();
            final controller = _InterestController(
              createTestAsmrServices(),
              seedSleep: false,
            );
            final preferences = switch (type) {
              MyInterestType.tags => controller.state,
              MyInterestType.voiceActors => controller.voices,
              MyInterestType.circles => controller.circles,
            };
            final alpha = preferences.resolve('Alpha');
            final manual = preferences.resolve('Manual');
            final automatic = preferences.resolve('Z automatic');
            final secondAutomatic = preferences.resolve('Y automatic');
            final hidden = preferences.resolve('Excluded');
            final hiddenAutomatic = preferences.resolve('Excluded automatic');
            preferences.learned.addAll({
              automatic: 20,
              secondAutomatic: 10,
              hiddenAutomatic: 30,
            });
            preferences.manualInterests.addAll({manual, automatic});
            preferences.excluded.addAll({hidden, hiddenAutomatic});
            for (final key in ['online:1', 'online:2']) {
              preferences.mergeTag(AsmrTag(key: key, name: 'Same name'));
            }
            addTearDown(fixture.dispose);
            addTearDown(controller.dispose);
            tester.view.physicalSize = Size(
              platform == TargetPlatform.android ? 390 : 960,
              800,
            );
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await tester.pumpWidget(
              fixture.build(
                Theme(
                  data: ThemeData(platform: platform),
                  child: MyTagManagementPage(excluded: excluded, type: type),
                ),
                overrides: [
                  asmrLibraryControllerProvider.overrideWithValue(controller),
                ],
              ),
            );
            await tester.pumpAndSettle();
            AppElementChip chip(String key) =>
                tester.widget<AppElementChip>(find.byKey(ValueKey(key)));
            List<String> order() => tester
                .widgetList<AppElementChip>(find.byType(AppElementChip))
                .map((chip) => (chip.key! as ValueKey<String>).value)
                .toList();
            final initial = order();
            if (excluded) {
              expect(initial.take(2), [hidden, hiddenAutomatic]);
              expect(chip(hidden).selected, isTrue);
              expect(chip(automatic).onPressed, isNotNull);
            } else {
              expect(initial.take(3), [automatic, secondAutomatic, manual]);
              expect(find.byKey(ValueKey(hidden)), findsNothing);
              expect(find.byKey(ValueKey(hiddenAutomatic)), findsNothing);
              expect(chip(automatic).selected, isTrue);
              expect(chip(automatic).onPressed, isNull);
              expect(chip(automatic).muted, isTrue);
              expect(chip(manual).muted, type == MyInterestType.tags);
              expect(chip(secondAutomatic).onPressed, isNull);
              expect(
                find.byTooltip(fixture.languageProvider.tr(type.listenedKey)),
                findsNWidgets(type == MyInterestType.tags ? 3 : 2),
              );
              expect(chip(manual).selected, isTrue);
              expect(chip(manual).onPressed, isNotNull);
            }
            await tester.tap(find.byKey(ValueKey(alpha)));
            await tester.pumpAndSettle();
            expect(chip(alpha).selected, isTrue);
            expect(order(), initial);
            expect(preferences.manualInterests, {manual, automatic});
            await tester.tap(find.byKey(ValueKey(alpha)));
            await tester.pumpAndSettle();
            expect(chip(alpha).selected, isFalse);
            expect(order(), initial);

            await tester.tap(find.byKey(const ValueKey('online:2')));
            await tester.pumpAndSettle();
            expect(chip('online:2').selected, isTrue);
            expect(chip('online:1').selected, isFalse);
            expect(order(), initial);
            if (!excluded) {
              await tester.enterText(find.byType(TextField), 'Excluded');
              await tester.pumpAndSettle();
              expect(find.byType(AppElementChip), findsNothing);
              preferences.excluded.clear();
              controller.notifyListeners();
              await tester.pumpAndSettle();
              expect(chip(hidden).selected, isFalse);
              expect(chip(hiddenAutomatic).selected, isTrue);
              expect(preferences.learned[hiddenAutomatic], 30);
              await tester.enterText(find.byType(TextField), 'Same name');
              await tester.pumpAndSettle();
              expect(chip('online:2').selected, isTrue);
              expect(chip('online:1').selected, isFalse);
            }
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
    testWidgets(
      'tag catalog uses floating header and retains search on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices())
          ..state.learned.clear();
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyTagManagementPage(excluded: false),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final header = tester.widget<TopPageHeader>(find.byType(TopPageHeader));
        expect(header.leading, isA<BackButton>());
        expect(
          find.descendant(
            of: find.byType(TopPageHeader),
            matching: find.byType(TextField),
          ),
          findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), 'not a known tag');
        await tester.pump();
        expect(find.byType(AppElementChip), findsNothing);
        await tester.enterText(find.byType(TextField), 'sleep');
        await tester.pump();
        expect(find.byType(AppElementChip), findsOneWidget);
        await tester.tap(find.byType(AppElementChip));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.widget<AppElementChip>(find.byType(AppElementChip)).selected,
          isFalse,
        );
        expect(controller.state.manualInterests, {'local:sleep'});
        await tester.tap(find.byType(AppElementChip));
        await tester.pumpAndSettle();
        expect(
          tester.widget<AppElementChip>(find.byType(AppElementChip)).selected,
          isTrue,
        );
        expect(controller.removals, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'history shows a dated timeline beside two-line artwork rows on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        tester.view.physicalSize = Size(
          platform == TargetPlatform.android ? 390 : 960,
          900,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final track = MusicTrack(
          path: '/unavailable/track.mp3',
          displayName: 'Track',
          groupKey: 'work',
          groupTitle: 'Folder name instead of the work title',
          groupSubtitle: '',
          isSingle: false,
        );
        const workTitle =
            'Actual metadata work title that wraps to two lines beside the cover on small screens';
        final target = fixture.library.audioDetailTargetForTrack(track);
        fixture.library.detailCacheService.markChanged(
          AudioDetail.empty(target).copyWith(workTitle: workTitle),
        );
        final remote = MusicTrack(
          path: 'https://example.com/track.mp3',
          displayName: 'Remote track',
          groupKey: 'remote',
          groupTitle: 'Wrong legacy folder label',
          groupSubtitle: '',
          isSingle: false,
          remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
          remoteMetadata: const {'title': 'Remote metadata work title'},
        );
        final recent = DateTime(2026, 1, 1, 9, 2);
        final previousDay = DateTime(2025, 12, 31, 23, 58);
        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: platform),
              child: const MyPage(tabIndex: 3),
            ),
            overrides: [
              listeningActivityProvider.overrideWith(
                (ref) => Stream.value(
                  ListeningActivityView(
                    history: [
                      ListeningHistoryEntry(
                        workKey: 'work',
                        track: track,
                        lastPlayedAt: recent.toUtc(),
                      ),
                      for (var i = 0; i < 8; i++)
                        ListeningHistoryEntry(
                          workKey: 'remote-$i',
                          track: remote,
                          lastPlayedAt: switch (i) {
                            0 => recent.subtract(const Duration(minutes: 1)),
                            1 => previousDay,
                            _ => null,
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
        await pumpAndSettleWithAsync(tester);
        final card = find.byKey(const ValueKey('my-history-card-work'));
        final title = find.descendant(of: card, matching: find.byType(Text));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        final row = tester.widget<FileTreeRow>(card);
        final text = tester.widget<Text>(title);
        expect(row.titleMaxLines, 2);
        expect(text.data, workTitle);
        expect(text.maxLines, 2);
        expect(text.overflow, TextOverflow.ellipsis);
        final cover = find.descendant(
          of: card,
          matching: find.byType(CoverArtworkFrame),
        );
        expect(tester.getSize(cover), const Size(48, 36));
        final rowBounds = tester.getRect(card);
        final coverBounds = tester.getRect(cover);
        final leftInset = coverBounds.left - rowBounds.left;
        expect(coverBounds.top - rowBounds.top, closeTo(leftInset, .1));
        expect(rowBounds.bottom - coverBounds.bottom, closeTo(leftInset, .1));
        expect(
          tester.getRect(cover).right,
          lessThan(tester.getRect(title).left),
        );
        expect(
          tester.getSize(card).height,
          FileTreeRow.layoutHeight(
            tester.element(card),
            minHeight: row.minHeight,
            titleMaxLines: 2,
          ),
        );
        final nextCard = find.byKey(const ValueKey('my-history-card-remote-0'));
        expect(tester.getSize(nextCard), tester.getSize(card));
        expect(tester.getTopLeft(nextCard), tester.getBottomLeft(card));
        final localizations = MaterialLocalizations.of(tester.element(card));
        final recentHeading = find.text(localizations.formatShortDate(recent));
        final earlierHeading = find.text(
          localizations.formatShortDate(previousDay),
        );
        final firstMarker = find.byKey(const ValueKey('my-history-time-work'));
        final nextMarker = find.byKey(
          const ValueKey('my-history-time-remote-0'),
        );
        final earlierMarker = find.byKey(
          const ValueKey('my-history-time-remote-1'),
        );
        final timeLabel = find.descendant(
          of: firstMarker,
          matching: find.text('09:02'),
        );
        final dot = find.descendant(
          of: firstMarker,
          matching: find.byType(DecoratedBox),
        );
        Finder line(Finder marker) =>
            find.descendant(of: marker, matching: find.byType(ColoredBox));

        expect(recentHeading, findsOneWidget);
        expect(earlierHeading, findsOneWidget);
        expect(tester.getBottomLeft(recentHeading).dy, lessThan(rowBounds.top));
        expect(
          tester.getTopLeft(earlierHeading).dy,
          greaterThan(tester.getBottomLeft(nextCard).dy),
        );
        expect(tester.getBottomRight(timeLabel).dx, lessThan(rowBounds.left));
        expect(
          tester.getBottomLeft(timeLabel).dy,
          lessThan(tester.getTopLeft(dot).dy),
        );
        expect(
          tester.getCenter(dot).dx,
          closeTo(tester.getCenter(line(firstMarker)).dx, .1),
        );
        expect(
          tester.getBottomLeft(dot).dy,
          closeTo(tester.getTopLeft(line(firstMarker)).dy, .1),
        );
        expect(
          find.descendant(of: earlierMarker, matching: find.text('23:58')),
          findsOneWidget,
        );
        expect(line(nextMarker), findsNothing);
        expect(line(earlierMarker), findsNothing);
        expect(
          find.byKey(const ValueKey('my-history-time-remote-2')),
          findsNothing,
        );
        final interests = find.byKey(
          ValueKey(
            'my-section-header-${fixture.languageProvider.tr('my_interests')}',
          ),
        );
        final history = find.byKey(
          ValueKey(
            'my-section-header-${fixture.languageProvider.tr('my_history')}',
          ),
        );
        expect(
          tester.getTopLeft(history).dy,
          greaterThan(tester.getBottomLeft(interests).dy),
        );
        expect(find.text('Remote metadata work title'), findsWidgets);
        if (platform == TargetPlatform.windows) {
          List<InteractiveInkFeature> visibleInk(Finder cover) {
            final material = find.descendant(
              of: cover,
              matching: find.byType(Material),
            );
            late final dynamic controller = Material.of(
              tester.element(
                find.descendant(
                  of: material,
                  matching: find.byType(AppEntryInkWell),
                ),
              ),
            );
            return (controller.debugInkFeatures as List<InkFeature>? ?? [])
                .whereType<InteractiveInkFeature>()
                .where((feature) => feature.color.a > 0)
                .toList();
          }

          await tester.pumpAndSettle();
          final colors = Theme.of(tester.element(card)).colorScheme;
          final bounds = tester.getRect(card);
          expect(visibleInk(card), isEmpty);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(card));
          await tester.pumpAndSettle();
          expect(visibleInk(card).single.color, appHoverTint(colors));
          expect(tester.getRect(card), bounds);
          final position = Scrollable.of(tester.element(card)).position;
          final start = position.pixels;
          position.jumpTo(start + bounds.height);
          await tester.pump();
          expect(tester.getRect(nextCard).contains(bounds.center), isTrue);
          expect(visibleInk(nextCard), isEmpty);
          position.jumpTo(start);
          await pumpUntilUiIdle(tester);
          await mouse.moveTo(tester.getCenter(nextCard));
          await tester.pumpAndSettle();
          expect(visibleInk(card), isEmpty);
          expect(visibleInk(nextCard).single.color, appHoverTint(colors));
          await mouse.moveTo(Offset.zero);
          await tester.pumpAndSettle();
          expect(visibleInk(nextCard), isEmpty);
          expect(fixture.playback.activeSessions, isEmpty);
        }
        await pumpUntilUiIdle(tester);
        fixture.library.detailCacheService.markChanged(
          AudioDetail.empty(
            target,
          ).copyWith(workTitle: 'Edited actual work title'),
        );
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, 'Edited actual work title');
        await fixture.settings.setWorkNameDisplay(WorkNameDisplay.folderName);
        await pumpAndSettleWithAsync(tester);
        expect(
          tester.widget<Text>(title).data,
          PathDisplay.folderName(target.targetPath),
        );
        expect(find.text('Remote metadata work title'), findsWidgets);
        await fixture.settings.setWorkNameDisplay(WorkNameDisplay.workTitle);
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, 'Edited actual work title');
        fixture.library.detailCacheService.markChanged(
          AudioDetail.empty(target),
        );
        await pumpAndSettleWithAsync(tester);
        expect(
          tester.widget<Text>(title).data,
          PathDisplay.folderName(target.targetPath),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('My page empty state and interval interaction on $platform', (
      tester,
    ) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      setTestViewport(tester, const Size(960, 800));
      await tester.pumpWidget(
        fixture.build(
          Theme(
            data: ThemeData(platform: platform),
            child: const MyPage(tabIndex: 3),
          ),
          overrides: [
            listeningActivityProvider.overrideWith(
              (ref) => Stream.value(const ListeningActivityView()),
            ),
          ],
        ),
      );
      await pumpAndSettleWithAsync(tester);
      final i18n = fixture.languageProvider;
      expect(find.text(i18n.tr('my_listening_time')), findsOneWidget);
      expect(find.text(i18n.tr('my_no_history')), findsOneWidget);
      final listeningCard = find
          .ancestor(
            of: find.byKey(
              ValueKey('my-section-header-${i18n.tr('my_listening_time')}'),
            ),
            matching: find.byType(Card),
          )
          .first;
      final collectionsButton = find.byKey(
        const ValueKey('my_collections_button'),
      );
      final interestsCard = find
          .ancestor(
            of: find.byKey(
              ValueKey('my-section-header-${i18n.tr('my_interests')}'),
            ),
            matching: find.byType(Card),
          )
          .first;
      final collectionsCard = tester.widget<Card>(
        find
            .ancestor(of: collectionsButton, matching: find.byType(Card))
            .first,
      );
      final collectionsInk = tester.widget<AppEntryInkWell>(
        find.descendant(
          of: collectionsButton,
          matching: find.byType(AppEntryInkWell),
        ),
      );
      final expectedCardRadius = BorderRadius.circular(
        AppDesignTokens.of(tester.element(collectionsButton)).radiusCard,
      );
      expect(collectionsCard.clipBehavior, Clip.antiAlias);
      expect(collectionsInk.borderRadius, expectedCardRadius);
      expect(
        tester.getTopLeft(collectionsButton).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(listeningCard).dy),
      );
      expect(
        tester.getTopLeft(interestsCard).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(collectionsButton).dy),
      );
      final headerHeights = <double>[];
      for (final label in ['my_listening_time', 'my_history', 'my_interests']) {
        final header = find.byKey(
          ValueKey('my-section-header-${i18n.tr(label)}'),
        );
        await tester.ensureVisible(header);
        final bounds = tester.getRect(header);
        final card = find
            .ancestor(of: header, matching: find.byType(Card))
            .first;
        final cardWidget = tester.widget<Card>(card);
        expect(cardWidget.shape, isNull);
        expect(cardWidget.color, isNull);
        expect(bounds.top - tester.getRect(card).top, closeTo(12, .1));
        headerHeights.add(bounds.height);
      }
      expect(headerHeights.toSet().length, 1);
      expect(find.textContaining('（前'), findsNothing);
      TextStyle labelStyle(String key) => tester
          .widget<RichText>(
            find.descendant(
              of: find.text(i18n.tr(key)),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style!;
      final titleStyle = labelStyle('my_listening_time');
      expect(labelStyle('my_history'), titleStyle);
      expect(labelStyle('my_interests'), titleStyle);
      final tags = find.byKey(const ValueKey('my-interest-tab-tags'));
      final voices = find.byKey(const ValueKey('my-interest-tab-voices'));
      final circles = find.byKey(const ValueKey('my-interest-tab-circles'));
      final mutedTitle = titleStyle.copyWith(
        color: Theme.of(
          tester.element(tags),
        ).colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
      );
      expect(labelStyle('my_voice_interests'), mutedTitle);
      expect(labelStyle('my_circle_interests'), mutedTitle);
      for (final tab in [tags, voices, circles]) {
        final style = tester.widget<TextButton>(tab).style!;
        expect(style.backgroundColor!.resolve({}), Colors.transparent);
        expect(
          style.overlayColor!.resolve({WidgetState.hovered}),
          Colors.transparent,
        );
      }
      expect(
        tester.getTopLeft(find.text(i18n.tr('my_interests'))).dx,
        tester.getTopLeft(find.text(i18n.tr('my_history'))).dx,
      );
      await tester.ensureVisible(voices);
      final voiceBounds = tester.getRect(voices);
      final voiceLabel = find.text(i18n.tr('my_voice_interests'));
      final restingWidth = tester.getRect(voiceLabel).width;
      final isWindows = platform == TargetPlatform.windows;
      final pointer = await tester.createGesture(
        kind: isWindows ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      final accent = Theme.of(tester.element(voices)).colorScheme.primary;
      if (isWindows) {
        await pointer.addPointer(location: Offset.zero);
        await pointer.moveTo(voiceBounds.center);
        await tester.pumpAndSettle();
        expect(labelStyle('my_voice_interests').color, accent);
      }
      await pointer.down(voiceBounds.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(labelStyle('my_voice_interests').color, accent);
      expect(tester.getRect(voices), voiceBounds);
      expect(tester.getRect(voiceLabel).width, closeTo(restingWidth, .01));
      await pointer.up();
      if (isWindows) await pointer.removePointer();
      await pumpUntilUiIdle(tester);
      await pumpAndSettleWithAsync(tester);
      expect(find.text(i18n.tr('my_no_voice_interests')), findsOneWidget);
      expect(labelStyle('my_voice_interests'), titleStyle);
      expect(labelStyle('my_interests'), mutedTitle);
      final heading = find.text(i18n.tr('my_listening_time'));
      await tester.ensureVisible(heading);
      final headingBounds = tester.getRect(heading);
      final durationBounds = tester.getRect(
        find.byKey(const ValueKey('listening-duration')),
      );
      expect(headingBounds.center.dy, closeTo(durationBounds.center.dy, .1));
      expect(headingBounds.right, lessThan(durationBounds.left));
      expect(
        durationBounds.right,
        closeTo(
          tester
              .getRect(
                find.byKey(
                  ValueKey('my-section-header-${i18n.tr('my_listening_time')}'),
                ),
              )
              .right,
          .1,
        ),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('listening-chart-intervals')))
            .dy,
        greaterThanOrEqualTo(
          tester
              .getBottomLeft(find.byKey(const ValueKey('listening-chart-bars')))
              .dy,
        ),
      );
      await tester.ensureVisible(find.text(i18n.tr('my_interval_quarter')));
      await tester.tap(find.text(i18n.tr('my_interval_quarter')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(
              find.ancestor(
                of: find.text(i18n.tr('my_interval_quarter')),
                matching: find.byType(ChoiceChip),
              ),
            )
            .selected,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }
}

class _CountingListeningDays extends ListBase<ListeningDay> {
  _CountingListeningDays(this.values);
  final List<ListeningDay> values;
  int reads = 0;
  @override
  int get length => values.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  ListeningDay operator [](int index) {
    reads++;
    return values[index];
  }

  @override
  void operator []=(int index, ListeningDay value) =>
      throw UnsupportedError('immutable');
}

class _InterestController extends AsmrLibraryController {
  _InterestController(TestAsmrServices services, {bool seedSleep = true})
    : super(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      ) {
    if (!seedSleep) return;
    final sleep = state.resolve('Sleep');
    state.setInterested(sleep, true);
    state.learned[sleep] = 1;
  }
  final voices = AsmrTagPreferences();
  final circles = AsmrTagPreferences();
  int circleSaves = 0;
  bool failCreatorSave = false;
  int voiceSaves = 0;
  int voiceInterestReads = 0;
  @override
  List<AsmrTagInterest> get voiceActorInterests {
    voiceInterestReads++;
    return voices.listenedInterests;
  }

  @override
  List<AsmrTagInterest> get listenedVoiceActorInterests =>
      voices.listenedInterests;
  @override
  Set<String> get manualInterestVoiceActorKeys => voices.manualInterests;
  @override
  Set<String> get excludedVoiceActorKeys => voices.excluded;
  @override
  List<AsmrTagInterest> get circleInterests => circles.listenedInterests;
  @override
  List<AsmrTagInterest> get listenedCircleInterests =>
      circles.listenedInterests;
  @override
  Set<String> get manualInterestCircleKeys => circles.manualInterests;
  @override
  Set<String> get excludedCircleKeys => circles.excluded;
  @override
  List<AsmrTag> get allCircles => circles.tags.values.toList();
  @override
  bool get circleCatalogComplete => true;
  @override
  Future<void> ensureCircleCatalog({bool force = false}) async {}
  @override
  Future<void> applyCircleSelections({
    bool excluded = false,
    required Map<String, bool> changes,
  }) async {
    if (failCreatorSave) throw StateError('save failed');
    circleSaves++;
    for (final change in changes.entries) {
      if (excluded) {
        change.value
            ? circles.excluded.add(change.key)
            : circles.excluded.remove(change.key);
      } else {
        circles.setInterested(change.key, change.value);
      }
    }
    notifyListeners();
  }

  @override
  List<AsmrTag> get allVoiceActors => voices.tags.values.toList();
  @override
  bool get voiceActorCatalogComplete => true;
  @override
  Future<void> ensureVoiceActorCatalog({bool force = false}) async {}
  @override
  Future<void> applyVoiceActorSelections({
    bool excluded = false,
    required Map<String, bool> changes,
  }) async {
    if (failCreatorSave) throw StateError('save failed');
    voiceSaves++;
    for (final change in changes.entries) {
      if (excluded) {
        change.value
            ? voices.excluded.add(change.key)
            : voices.excluded.remove(change.key);
      } else {
        voices.setInterested(change.key, change.value);
      }
    }
    notifyListeners();
  }

  final state = AsmrTagPreferences();
  @override
  Future<void> ensureTagInterests({List<MusicTrack>? localTracks}) async {}
  int removals = 0;
  int interestReads = 0;
  @override
  List<AsmrTagInterest> get interestTags {
    interestReads++;
    return state.fillInterestSlots(state.rankedListeningInterests);
  }

  @override
  List<AsmrTag> get allTags => state.tags.values.toList();
  @override
  Set<String> get manualInterestTagKeys => state.manualInterests;
  @override
  Set<String> get excludedTagKeys => state.excluded;
  @override
  bool get tagCatalogComplete => true;
  @override
  Future<void> ensureTagCatalog({bool force = false}) async {}
}

class _PendingInterestController extends _InterestController {
  _PendingInterestController(super.services);
  final ready = Completer<void>();

  @override
  Future<void> ensureTagInterests({List<MusicTrack>? localTracks}) =>
      ready.future;
}

class _ListeningRepository implements ListeningActivityRepository {
  _ListeningRepository();

  _ListeningRepository.withHistory(int count, {DateTime? newestPlayback})
    : history = [
        for (var i = 0; i < count; i++)
          ListeningHistoryEntry(
            workKey: 'history-$i',
            lastPlayedAt: newestPlayback?.subtract(Duration(minutes: i)),
            legacyOrder: i,
            track: MusicTrack(
              path: 'https://example.com/history-$i.mp3',
              displayName: 'Track $i',
              groupKey: 'work-$i',
              groupTitle: 'Work $i',
              groupSubtitle: '',
              isSingle: false,
              remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
              remoteMetadata: {'title': 'Work $i'},
            ),
          ),
      ];

  List<ListeningDay> days = const [];
  List<ListeningHistoryEntry> history = const [];
  int dayReads = 0;
  int historyReads = 0;
  @override
  Future<List<ListeningDay>> loadDays() async {
    dayReads++;
    return days;
  }

  @override
  Future<Map<String, int>> loadWorkTotalMilliseconds(
    Iterable<String> workKeys,
  ) async => const <String, int>{};

  @override
  Future<int> countHistory() async => history.length;

  @override
  Future<List<ListeningHistoryEntry>> loadHistory({
    int offset = 0,
    int limit = 40,
  }) async {
    historyReads++;
    return history.skip(offset).take(limit).toList();
  }

  @override
  Future<ListeningHistoryEntry?> removeHistoryEntry(String workKey) async {
    final removed = history
        .where((entry) => entry.workKey == workKey)
        .firstOrNull;
    history = history.where((entry) => entry.workKey != workKey).toList();
    return removed;
  }

  @override
  Future<void> restoreHistoryEntry(ListeningHistoryEntry entry) async {
    history = [...history, entry]
      ..sort((a, b) => a.legacyOrder.compareTo(b.legacyOrder));
  }

  @override
  Future<MusicTrack?> findTrack(String workKey) async => null;
  @override
  Future<bool> importBatch(
    String batchId,
    List<ListeningDayContribution> days,
  ) async {
    history = [
      for (final day in days)
        for (final work in day.works)
          ListeningHistoryEntry(workKey: work.workKey, track: work.track),
    ];
    return history.isNotEmpty;
  }

  @override
  Future<void> seedHistory(List<ListeningHistoryEntry> entries) async {}
}

class _HistoryCoverGateway extends FileCachePlatformGateway {
  @override
  Future<String?> resolveTrackCover({
    required String path,
    String? groupKey,
    String? rootFolder,
    bool propagateFailure = false,
  }) async => null;
}
