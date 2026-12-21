import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/runtime_test_models.dart';
import 'package:doujin_audio/features/library/presentation/library_tab.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/bold_add_icon.dart';
import 'package:doujin_audio/core/widgets/library_edit_icon.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/features/library/presentation/library_search_page.dart';
import 'package:doujin_audio/features/library/presentation/library_search_all_results.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_tree_widgets.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_empty_scan.dart';
import 'package:doujin_audio/features/library/presentation/library_view_models.dart';
import 'package:doujin_audio/features/library/presentation/library_tree_list.dart';
import 'package:doujin_audio/app/application/browse_page_state_store.dart';
import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/browse_page_scroll.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_edit.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/library/presentation/dlsite_metadata_review_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/library/presentation/library_card_artwork.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/app_search_suggestions.dart';
import 'package:doujin_audio/core/widgets/animated_reorder.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/features/library/presentation/library_edit_tree_projection.dart';
import 'package:doujin_audio/features/library/presentation/library_edit_tree_tiles.dart';
import 'package:doujin_audio/core/widgets/glass_refresh_indicator.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/features/library/presentation/library_removal_feedback.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/features/library/application/library_entry_editor_service.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/library_organizer.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/japanese_asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

class _LocalDownloadOneApi extends AsmrApiService {
  @override
  Future<AsmrWorkPage> searchWorks({
    required String keyword,
    required String order,
    required String sort,
    int page = 1,
    int pageSize = 40,
    String? token,
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) async => AsmrWorkPage(
    works: const [],
    currentPage: page,
    pageSize: pageSize,
    totalCount: 0,
  );
}

class _LocalDownloadJapaneseApi extends JapaneseAsmrApiService {
  final result = Completer<AsmrWork>();

  @override
  Future<AsmrWorkPage> searchWorks({
    required String keyword,
    int page = 1,
    int pageSize = 40,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    expect(keyword, 'RJ123456');
    return AsmrWorkPage(
      works: [await result.future],
      currentPage: page,
      pageSize: pageSize,
      totalCount: 1,
    );
  }

  @override
  Future<List<AsmrTrackFile>> fetchTrackTree(
    AsmrWork work, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async => [
    AsmrTrackFile.fromJson(const {
      'type': 'audio',
      'title': 'chapter.mp3',
      'mediaDownloadUrl': 'https://example.com/chapter.mp3',
    }),
  ];
}

class _QueuedEntryEditorService extends LibraryEntryEditorService {
  final List<Future<LibraryEntryDiskSnapshot>> responses;

  _QueuedEntryEditorService(this.responses);

  @override
  Future<LibraryEntryDiskSnapshot> loadDiskSnapshot(String libraryPath) {
    return responses.removeAt(0);
  }
}

class _PendingLibrarySort extends LibrarySortedSnapshotNotifier {
  int builds = 0;

  @override
  LibrarySortedSnapshotState build() {
    builds++;
    return (nodes: const [], error: null);
  }

  void finish(List<LibraryNode> nodes) {
    state = (nodes: nodes, error: null);
  }
}

class _ReadCountingTrackNode extends TrackNode {
  _ReadCountingTrackNode(super.track);
  int reads = 0;

  @override
  MusicTrack get track {
    reads++;
    return super.track;
  }
}

class _NoCoverArtworkCacheService extends CoverArtworkCacheService {
  _NoCoverArtworkCacheService() : super(libraryService: LibraryService());

  @override
  Future<String?> futureForFolder(String folderPath) =>
      SynchronousFuture<String?>(null);

  @override
  Future<String?> futureForTrack(MusicTrack? track, {String? trackPath}) =>
      SynchronousFuture<String?>(null);
}

Finder _libraryEditAction(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
);

Finder get _libraryListViews =>
    find.byWidgetPredicate((widget) => widget is ListView);

Set<String> _selectedSortControls(WidgetTester tester) {
  final controls =
      tester.widget(
            find.byWidgetPredicate((widget) => widget is SegmentedButton),
          )
          as dynamic;
  return (controls.selected as Set<Object>)
      .map((value) => value.toString().split('.').last)
      .toSet();
}

Future<void> _waitForLibraryProjection(
  WidgetTester tester,
  bool Function() isReady,
) async {
  // Isolate work and its zero-delay preparation slices both need an event-loop
  // turn. Advance one microsecond so slices cannot stall at a frozen deadline;
  // the incoming animation still starts at zero in its first installed frame.
  for (var attempt = 0; attempt < 1000; attempt++) {
    await tester.pump(const Duration(microseconds: 1));
    if (isReady()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('Library projection did not become ready');
}

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);
  late Database testDatabase;
  setUp(() async {
    testDatabase = await AppDatabase.instance.databaseForTest;
  });

  Future<void> finishLibraryTest(
    WidgetTester tester,
    AppRuntimeWidgetTestFixture fixture,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // SQLite completions need real I/O and the widget test's microtask queue.
    var drained = false;
    var removalFailures = 0;
    final drain = fixture.undoableRemovalService
        .commitPending()
        .then((failures) {
          removalFailures = failures;
          return fixture.runtimeGraph.library.detailCacheService
              .suspendAndWait();
        })
        .then((_) => fixture.runtimeGraph.library.flushPendingPersistence())
        .then((_) => testDatabase.rawQuery('SELECT 1'))
        .then((_) => drained = true);
    for (var i = 0; i < 2000 && !drained; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 5));
    }
    expect(drained, isTrue);
    await drain;
    expect(removalFailures, 0);
  }

  setUp(UiInteractionCoordinator.instance.resetForTest);
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final libraryPage in [true, false]) {
      testWidgets(
        '${libraryPage ? 'library' : 'playlist'} empty state fades after clear and restore on $platform',
        (tester) async {
          final fixture = AppRuntimeWidgetTestFixture(
            coverArtworkCacheService: _NoCoverArtworkCacheService(),
          );
          addTearDown(fixture.dispose);
          final track = testMusicTrack(
            name: 'Fade transition track',
            path: '/fade/track.mp3',
            groupKey: '/fade/track.mp3',
            groupTitle: 'Fade transition track',
            isSingle: true,
          );
          final session = libraryPage ? null : PlaybackSession(
            id: 'fade-empty-session',
            currentTrackPath: track.path,
            loopMode: SessionLoopMode.single,
            nonSingleLoopMode: SessionLoopMode.single,
            volume: 1,
            createdAt: DateTime(2026),
            state: const PlayerState(false, ProcessingState.ready),
          );
          if (session != null) addTearDown(session.shutdown);
          fixture.library.addTracks([track], persist: false);
          fixture.library.syncPresentationState(isInitialized: true);
          if (session != null) fixture.playbackService.registerSession(session);
          void publishSessions(bool populated) {
            fixture.playbackService.syncSlice(
              activeSessions: populated && session != null ? [session] : const [],
              playingSessionCount: 0,
              focusedSessionId: populated ? session?.id : null,
              coverGeneration: 0,
              isInitialized: true,
            );
          }

          publishSessions(true);
          await tester.pumpWidget(
            fixture.build(
              libraryPage ? const LibraryTab() : const PlaylistTab(),
            ),
          );
          final emptyCard = find.byKey(
            ValueKey(
              libraryPage
                  ? 'library_empty_state_card'
                  : 'playlist_empty_state_card',
            ),
          );
          await pumpUntilFound(
            tester,
            find.text('Fade transition track', findRichText: true),
          );
          await pumpUntilUiIdle(tester);
          expect(emptyCard, findsNothing);

          if (libraryPage) {
            fixture.library.removeTracksByPath([track.path]);
          } else {
            fixture.playbackService.removeSessions([session!.id]);
            publishSessions(false);
          }
          await pumpUntilFound(tester, emptyCard);
          double opacity() => tester
              .widget<FadeTransition>(
                find
                    .ancestor(
                      of: emptyCard,
                      matching: find.byType(FadeTransition),
                    )
                    .first,
              )
              .opacity
              .value;
          expect(opacity(), lessThan(1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(opacity(), inExclusiveRange(0, 1));
          await tester.pump(const Duration(milliseconds: 150));
          expect(opacity(), 1);
          await pumpUntilUiIdle(tester);

          if (libraryPage) {
            fixture.library.addTracks([track], persist: false);
          } else {
            fixture.playbackService.registerSession(session!);
            publishSessions(true);
          }
          var sawEmptyFadeOut = false;
          for (var tick = 0; tick < 160; tick++) {
            await tester.pump(const Duration(milliseconds: 25));
            if (emptyCard.evaluate().isEmpty) break;
            final effectiveOpacity = tester
                .widgetList<FadeTransition>(
                  find.ancestor(
                    of: emptyCard,
                    matching: find.byType(FadeTransition),
                  ),
                )
                .fold<double>(1, (value, fade) => value * fade.opacity.value);
            sawEmptyFadeOut |= effectiveOpacity > 0 && effectiveOpacity < 1;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
          }
          expect(sawEmptyFadeOut, isTrue);
          await pumpUntilFound(
            tester,
            find.text('Fade transition track', findRichText: true),
          );
          await pumpUntilNotFound(tester, emptyCard);
          expect(tester.takeException(), isNull);
          await finishLibraryTest(tester, fixture);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'library transitions retain cards while data theme and width stay reactive on $platform',
      (tester) async {
        setTestViewport(tester, const Size(450, 650));
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
        );
        final active = ValueNotifier(0);
        final dark = ValueNotifier(false);
        addTearDown(fixture.dispose);
        addTearDown(active.dispose);
        addTearDown(dark.dispose);
        fixture.library.addTracks([
          for (var i = 0; i < 30; i++)
            testMusicTrack(
              name: 'Retained track $i',
              path: '/retained/$i.mp3',
              groupKey: '/retained/$i.mp3',
              groupTitle: '',
              isSingle: true,
            ),
        ], persist: false);
        fixture.library.syncPresentationState(isInitialized: true);
        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<bool>(
              valueListenable: dark,
              builder: (context, value, child) => Theme(
                data: Theme.of(context).copyWith(
                  brightness: value ? Brightness.dark : Brightness.light,
                  colorScheme: value
                      ? ThemeData.dark().colorScheme
                      : ThemeData.light().colorScheme,
                ),
                child: child!,
              ),
              child: AppFadeThroughIndexedStack.lazy(
                indexListenable: active,
                separateHeader: true,
                itemCount: 2,
                itemBuilder: (_, i) => i == 0
                    ? LibraryTab(tabIndex: 0, activeTabIndexListenable: active)
                    : const SizedBox.shrink(),
              ),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
          ),
        );
        await pumpUntilLibraryTreeReady(tester, fixture.library);
        await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
        await tester.pumpAndSettle();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pumpAndSettle();
        final cards = find.byType(LibraryTreeItem);
        expect(cards, findsWidgets);
        final width = tester.getSize(cards.first).width;
        var cardBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is LibraryTreeItem) cardBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        for (var round = 0; round < 2; round++) {
          active.value = 1;
          await tester.pumpAndSettle();
          active.value = 0;
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(LibraryTab));
          final navigator = Navigator.of(context);
          unawaited(
            navigator.push<void>(
              buildAppPageRoute(
                context: context,
                child: const Scaffold(body: Text('Cover library')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          navigator.pop();
          await tester.pumpAndSettle();
        }
        expect(cardBuilds, 0);

        dark.value = true;
        await tester.pumpAndSettle();
        expect(
          Theme.of(tester.element(cards.first)).brightness,
          Brightness.dark,
        );
        expect(
          tester
              .widget<SwipeRevealCard>(find.byType(SwipeRevealCard).first)
              .closedColor,
          ThemeData.dark().colorScheme.surface,
        );
        tester.view.physicalSize = const Size(1280, 650);
        await tester.pumpAndSettle();
        expect(tester.getSize(cards.first).width, isNot(width));
        fixture.library.addTracks([
          testMusicTrack(
            name: '000 Newly published track',
            path: '/retained/new.mp3',
            groupKey: '/retained/new.mp3',
            groupTitle: '',
            isSingle: true,
          ),
        ], persist: false);
        await pumpUntilFound(
          tester,
          find.text('000 Newly published track', findRichText: true),
        );
        expect(cardBuilds, greaterThan(0));
        expect(tester.takeException(), isNull);
        await finishLibraryTest(tester, fixture);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'confirmed library search keeps prepared result rows stable after loading on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        fixture.library.addTracks(
          [
            testMusicTrack(
              name: 'Instant search result',
              path: '/instant-search.mp3',
              groupKey: '/instant-search.mp3',
              groupTitle: '',
              isSingle: true,
            ),
          ],
          persist: false,
        );
        await tester.runAsync(() => fixture.library.ensureCardSnapshot());
        var detailSubscriptions = 0;
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  buildAppPageRoute(
                    context: context,
                    duration: Duration.zero,
                    child: const LibrarySearchPage(),
                  ),
                ),
                child: const Text('Open first search'),
              ),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
            overrides: [
              libraryDetailRevisionProvider.overrideWith((ref) {
                detailSubscriptions++;
                return 0;
              }),
            ],
          ),
        );
        await tester.tap(find.text('Open first search'));
        await tester.pump();
        expect(find.byType(TextField), findsOneWidget);
        expect(find.byType(LibraryLoadingSkeleton), findsNothing);
        await pumpUntilFound(
          tester,
          find.byKey(const ValueKey('library_search_suggestions')),
        );
        expect(find.byType(LibrarySearchAllResults), findsNothing);
        await tester.enterText(find.byType(TextField), 'Instant');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();
        expect(find.byType(LibrarySearchAllResults), findsOneWidget);
        expect(detailSubscriptions, 1);
        final row = find.byKey(const ValueKey('search_/instant-search.mp3'));
        await pumpUntilFound(tester, row);
        await pumpUntilNotFound(tester, find.byType(LibraryLoadingSkeleton));
        expect(row, findsOneWidget);
        final entryElement = tester.element(row);
        for (final duration in [
          Duration.zero,
          const Duration(milliseconds: 16),
          const Duration(milliseconds: 80),
          const Duration(milliseconds: 180),
        ]) {
          await tester.pump(duration);
          expect(find.byType(LibraryLoadingSkeleton), findsNothing);
          expect(tester.element(row), same(entryElement));
          expect(
            find.text('Instant search result', findRichText: true),
            findsOneWidget,
          );
        }
        await finishLibraryTest(tester, fixture);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'library keeps one skeleton through sorting and row preparation on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final active = ValueNotifier(0);
        addTearDown(active.dispose);
        fixture.library.addTracks(
          [
            testMusicTrack(
              name: 'Deferred library track',
              path: '/deferred-library.mp3',
              groupKey: '/deferred-library.mp3',
              groupTitle: '',
              isSingle: true,
            ),
          ],
          persist: false,
        );
        fixture.library.syncPresentationState(isInitialized: true);
        final sorting = _PendingLibrarySort();
        const captureKey = ValueKey('library-opening-frame');
        await tester.pumpWidget(
          fixture.build(
            AppFadeThroughIndexedStack.lazy(
              indexListenable: active,
              itemCount: 2,
              itemBuilder: (_, index) => index == 0
                  ? const SizedBox()
                  : RepaintBoundary(
                      key: captureKey,
                      child: Builder(
                        builder: (context) => Theme(
                          data: Theme.of(context).copyWith(
                            colorScheme: const ColorScheme.light(
                              // Keep the shimmer highlight equal to the base while checking continuity.
 surfaceContainerLowest: Color(0xFFB0B0B0),
 surfaceContainer: Color(0xFFB0B0B0),
                              surfaceContainerHighest: Color(0xFFB0B0B0),
                            ),
                          ),
                          child: LibraryTab(activeTabIndexListenable: active),
                        ),
                      ),
                    ),
            ),
            overrides: [
              librarySortedSnapshotUiProvider.overrideWith(() => sorting),
            ],
          ),
        );
        active.value = 1;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(sorting.builds, 0);
        expect(find.byType(LibraryTreeList), findsNothing);
        expect(find.byType(LibraryLikeSkeletonCard), findsWidgets);
        expect(
          find.byKey(const ValueKey('library_search_button')),
          findsOneWidget,
        );
        final captureFinder = find.byKey(captureKey);
        final cover = find
            .descendant(
              of: find.byType(LibraryLikeSkeletonCard).first,
              matching: find.byType(ShimmerContainer),
            )
            .first;
        final point =
            tester.getCenter(cover) - tester.getTopLeft(captureFinder);
        final capture = tester.renderObject<RenderRepaintBoundary>(
          captureFinder,
        );
        Future<int> coverPixel() async => (await tester.runAsync(() async {
          final image = await capture.toImage();
          try {
            final bytes = (await image.toByteData())!;
            final pixel = point.dy.round() * image.width + point.dx.round();
            return bytes.getUint32(pixel * 4);
          } finally {
            image.dispose();
          }
        }))!;
        final initialCoverPixel = await coverPixel();
        for (var frame = 0; frame < 36; frame++) {
          await tester.pump(const Duration(milliseconds: 20));
          expect(
            await coverPixel(),
            initialCoverPixel,
            reason: 'loading frame $frame',
          );
          expect(find.byType(LibraryTreeList), findsNothing);
        }
        final skeleton = find.byType(LibraryLoadingSkeleton);
        expect(skeleton, findsOneWidget);
        final openingSkeleton = tester.element(skeleton);
        expect(sorting.builds, 1);
        sorting.finish(fixture.library.libraryCards);
        await pumpUntilFound(tester, find.byType(LibraryTreeList));
        final coordinator = UiInteractionCoordinator.instance;
        final projectionPause = Object();
        coordinator.beginInteraction(projectionPause, deferVisualUpdates: true);
        try {
          for (var frame = 0; frame < 4; frame++) {
            await tester.pump(const Duration(milliseconds: 50));
            expect(find.byType(LibrarySkeletonListView), findsOneWidget);
            expect(tester.element(skeleton), same(openingSkeleton));
            expect(await coverPixel(), initialCoverPixel);
          }
        } finally {
          coordinator.cancelInteraction(projectionPause);
        }
        await pumpUntilFound(tester, find.text('Deferred library track'));
        await pumpUntilNotFound(tester, skeleton);
        expect(find.byType(LibraryTreeList), findsOneWidget);
        final retained = tester.element(find.byType(LibraryTreeList));
        active.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        active.value = 1;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.element(find.byType(LibraryTreeList)), same(retained));
        expect(sorting.builds, 1);
        await finishLibraryTest(tester, fixture);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  Widget libraryRows(
    AppRuntimeWidgetTestFixture fixture,
    List<LibraryNode> nodes,
    ScrollController scroll, {
    int revision = 1,
    bool selecting = false,
    Set<String> selected = const {},
    ValueChanged<LibraryNode>? toggle,
    ValueChanged<LibraryNode>? hold,
  }) => BrowsePageScroll(
    pageKey: 'library',
    controller: scroll,
    child: LibraryTreeList(
      tree: nodes,
      structureRevision: revision,
      selectedPaths: selected,
      isSelectionMode: selecting,
      scrollController: scroll,
      i18n: fixture.languageProvider,
      topPadding: 12,
      bottomPadding: 20,
      cacheExtent: 0,
      physics: null,
      loadFolder: (_) async => null,
      currentStructureRevision: () => revision,
      onLongPress: hold ?? (_) {},
      onToggleSelect: toggle ?? (_) {},
    ),
  );

  Finder libraryRow(String path) => find.byWidgetPredicate(
    (widget) =>
        widget is AnimatedReorderItem &&
        widget.id == PathMatcher.equivalenceKey(path),
  );

  testWidgets(
    'local work separates voice actor long presses from the gap between actors',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _NoCoverArtworkCacheService(),
      );
      final scroll = ScrollController();
      addTearDown(fixture.dispose);
      addTearDown(scroll.dispose);
      final folder = FolderNode('Work with voices', '/library/voices');
      final held = <LibraryNode>[];
      await tester.pumpWidget(
        fixture.build(
          libraryRows(fixture, [folder], scroll, hold: held.add),
          overrides: [
            libraryDetailForTargetProvider.overrideWith(
              (ref, target) async => AudioDetail.empty(target).copyWith(
                voiceActors: ['Voice One', 'Voice Two'],
              ),
            ),
          ],
        ),
      );
      final first = find.text('Voice One');
      final second = find.text('Voice Two');
      await pumpUntilFound(tester, second);
      final firstBounds = tester.getRect(first);
      final secondBounds = tester.getRect(second);
      expect(secondBounds.left, greaterThan(firstBounds.right));

      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      if (isWindows) {
        final rightClick = await tester.startGesture(
          tester.getCenter(second),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pump(kPressTimeout + const Duration(milliseconds: 50));
        await rightClick.up();
      } else {
        await tester.longPress(second);
      }
      await tester.pumpAndSettle();
      final copy = find.text('Copy');
      expect(copy, findsOneWidget);
      expect(
        find.text(fixture.languageProvider.tr('select_multiple')),
        findsNothing,
      );
      expect(held, isEmpty);
      await tester.tapAt(
        tester.getBottomRight(find.byType(Scaffold).first) -
            const Offset(10, 10),
      );
      await tester.pumpAndSettle();

      final gap = Offset(
        (firstBounds.right + secondBounds.left) / 2,
        firstBounds.center.dy,
      );
      await tester.longPressAt(
        gap,
        kind: isWindows ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      expect(copy, findsNothing);
      expect(held, [folder]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final fixedExtent in [false, true]) {
      testWidgets(
        'library column resize preserves the first painted anchor (fixed=$fixedExtent) on $platform',
        (tester) async {
          setTestViewport(tester, const Size(1280, 650));
          final fixture = AppRuntimeWidgetTestFixture(
            coverArtworkCacheService: _NoCoverArtworkCacheService(),
          );
          final scroll = ScrollController();
          final store = BrowsePageStateStore();
          addTearDown(fixture.dispose);
          addTearDown(scroll.dispose);
          final nodes = List.generate(
            100,
            (index) => FolderNode('Work $index', '/resize/work-$index'),
          );
          Widget page() => fixture.build(
            Builder(
              builder: (context) => Theme(
                data: Theme.of(context).copyWith(
                  listTileTheme: ListTileThemeData(
                    minVerticalPadding: fixedExtent ? 0 : 12,
                  ),
                ),
                child: libraryRows(fixture, nodes, scroll),
              ),
            ),
            overrides: [
              browsePageStateStoreProvider.overrideWithValue(store),
              libraryDetailForTargetProvider.overrideWith(
                (ref, target) async => AudioDetail.empty(target),
              ),
            ],
          );
          await tester.pumpWidget(page());
          await _waitForLibraryProjection(
            tester,
            () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<ListView>(_libraryListViews).itemExtent,
            fixedExtent ? LibraryLikeCardMetrics.rootTileHeight : null,
          );
          scroll.jumpTo(scroll.position.maxScrollExtent / 2 + 17);
          await tester.pumpAndSettle();
          final visible =
              find.byType(AnimatedReorderItem).evaluate().where((element) {
                final rect = tester.getRect(
                  find.byElementPredicate((e) => e == element),
                );
                return rect.bottom > 0 && rect.top < 650;
              }).toList()..sort((a, b) {
                final aRect = tester.getRect(
                  find.byElementPredicate((e) => e == a),
                );
                final bRect = tester.getRect(
                  find.byElementPredicate((e) => e == b),
                );
                final vertical = aRect.top.compareTo(bRect.top);
                return vertical == 0
                    ? aRect.left.compareTo(bRect.left)
                    : vertical;
              });
          final original = visible.first;
          final id = (original.widget as AnimatedReorderItem).id;
          final anchor = find.byWidgetPredicate(
            (widget) => widget is AnimatedReorderItem && widget.id == id,
          );
          Finder removal() => find.descendant(
            of: anchor,
            matching: find.byType(UndoableRemovalTransition),
          );
          final originalState = tester.state(removal());
          final originalTop = tester.getTopLeft(anchor).dy;
          for (final width in [450.0, 1280.0]) {
            tester.view.physicalSize = Size(width, 650);
            await tester.pumpWidget(page());
            expect(anchor, findsOneWidget);
            expect(tester.element(anchor), same(original));
            expect(tester.state(removal()), same(originalState));
            expect(tester.getTopLeft(anchor).dy, closeTo(originalTop, 1));
            expect(tester.getRect(anchor).bottom, greaterThan(0));
            expect(tester.takeException(), isNull);
            await tester.pumpAndSettle();
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'library fixed rows match natural card heights at scaled responsive widths',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
        );
        addTearDown(fixture.dispose);
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final plain = testMusicTrack(
          name: 'Plain',
          path: '/fixed/plain.mp3',
          groupKey: '/fixed',
          groupTitle: 'Fixed',
          isSingle: true,
        );
        final featured = testMusicTrack(
          name: 'Video',
          path: '/fixed/video.mp4',
          groupKey: '/fixed',
          groupTitle: 'Fixed',
          isSingle: true,
        ).copyWith(isVideo: true);
        final nodes = <LibraryNode>[
          TrackNode(plain),
          TrackNode(featured),
          FolderNode('Root', '/fixed/root'),
        ];
        final browse = BrowsePageStateStore();
        Future<void> show(double width, double scale, bool natural) async {
          tester.view.physicalSize = Size(width, 650);
          browse.update('library', {
            'expanded': natural ? ['/fixed/root'] : [],
          });
          await tester.pumpWidget(
            fixture.build(
              MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 650),
                  textScaler: TextScaler.linear(scale),
                ),
                child: libraryRows(fixture, nodes, scroll),
              ),
              overrides: [
                browsePageStateStoreProvider.overrideWithValue(browse),
                libraryDetailForTargetProvider.overrideWith(
                  (ref, target) async => AudioDetail.empty(target),
                ),
              ],
            ),
          );
          await _waitForLibraryProjection(
            tester,
            () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
          );
          await tester.pump(const Duration(milliseconds: 1));
        }

        for (final width in [450.0, 1280.0]) {
          for (final scale in [1.0, 2.0]) {
            await show(width, scale, false);
            expect(
              tester.widget<ListView>(_libraryListViews).itemExtent,
              LibraryLikeCardMetrics.rootTileHeight,
            );
            final fixed = [
              for (final node in nodes)
                tester.getSize(libraryRow(node.path)).height,
            ];
            expect(fixed, everyElement(LibraryLikeCardMetrics.rootTileHeight));
            await tester.pumpWidget(const SizedBox.shrink());
            await show(width, scale, true);
            expect(
              tester.widget<ListView>(_libraryListViews).itemExtent,
              isNull,
            );
            expect([
              for (final node in nodes)
                tester.getSize(libraryRow(node.path)).height,
            ], fixed);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        }
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'library fixed rows skip intermediate cards and keep scrolling surfaces simple',
    (tester) async {
      setTestViewport(tester, const Size(450, 650));
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _NoCoverArtworkCacheService(),
      );
      addTearDown(fixture.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final nodes = List.generate(
        1000,
        (index) => index.isOdd
            ? FolderNode('Jump $index', '/fixed/work-$index')
            : TrackNode(
                testMusicTrack(
                  name: 'Jump $index',
                  path: '/fixed/jump-$index.mp3',
                  groupKey: '/fixed',
                  groupTitle: 'Fixed',
                  isSingle: true,
                ),
              ),
      );
      final built = <String>{};
      await tester.pumpWidget(
        fixture.build(
          libraryRows(fixture, nodes, scroll),
          overrides: [
            libraryDetailForTargetProvider.overrideWith((ref, target) async {
              built.add(target.targetPath);
              return AudioDetail.empty(target);
            }),
          ],
        ),
      );
      await _waitForLibraryProjection(
        tester,
        () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
      );
      expect(built.length, lessThan(15));
      expect(
        scroll.position.maxScrollExtent,
        closeTo(1000 * LibraryLikeCardMetrics.rootTileHeight + 32 - 650, 0.01),
      );
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(built.length, lessThan(30));
      expect(built, isNot(contains(nodes[500].path)));
      expect(find.text('Jump 999', findRichText: true), findsOneWidget);
      scroll.jumpTo(0);
      await tester.pump();
      expect(find.text('Jump 0', findRichText: true), findsOneWidget);
      await tester.pumpAndSettle();
      final list = find.byKey(const PageStorageKey<String>('library_list'));
      final cardContents = find.descendant(
        of: list,
        matching: find.byWidgetPredicate(
          (widget) => widget is LibraryLikeWorkCardContent ||
              widget is LibraryLikeSingleAudioCardContent,
        ),
      );
      expect(cardContents, findsWidgets);
      expect(
        find.ancestor(of: cardContents, matching: find.byType(PhysicalShape)),
        findsNothing,
      );
      final retainedCards = find
          .descendant(of: list, matching: find.byType(SwipeRevealCard))
          .evaluate()
          .toSet();
      expect(retainedCards, isNotEmpty);
      var retainedBuilds = 0;
      final previousRebuildHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousRebuildHook?.call(element, builtOnce);
        if (retainedCards.contains(element)) retainedBuilds++;
      };
      try {
        final gesture = await tester.startGesture(tester.getCenter(list));
        for (var frame = 0; frame < 12; frame++) {
          await gesture.moveBy(const Offset(0, -8));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(retainedBuilds, 0);
      } finally {
        debugOnRebuildDirtyWidget = previousRebuildHook;
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'library fixed rows preserve delete undo and committed row states',
    (tester) async {
      setTestViewport(tester, const Size(450, 650));
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _NoCoverArtworkCacheService(),
      );
      addTearDown(fixture.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final nodes = List.generate(
        3,
        (index) => TrackNode(
          testMusicTrack(
            name: 'Motion $index',
            path: '/fixed/motion-$index.mp3',
            groupKey: '/fixed',
            groupTitle: 'Fixed',
            isSingle: true,
          ),
        ),
      );
      var tree = List<LibraryNode>.of(nodes);
      var revision = 1;
      var rowTickers = true;
      Widget page() => fixture.build(
        TickerMode(
          enabled: rowTickers,
          child: libraryRows(fixture, tree, scroll, revision: revision),
        ),
        overrides: [
          libraryDetailForTargetProvider.overrideWith(
            (ref, target) async => AudioDetail.empty(target),
          ),
        ],
      );
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
      );
      Finder transition() => find.descendant(
        of: libraryRow(nodes.first.path),
        matching: find.byType(UndoableRemovalTransition),
      );
      final state = tester.state(transition());
      final oldKey = tester
          .widget<AnimatedReorderItem>(libraryRow(nodes.first.path))
          .key;
      final service = fixture.undoableRemovalService;
      Future<void> remove() async {
        expect(
          await service.stage(
            UndoableRemovalAction(
              key: libraryRemovalKey(nodes.first.path),
              commit: () {},
              undo: () {},
            ),
          ),
          isTrue,
        );
        await tester.pump();
        await tester.pump();
        expect(tester.state(transition()), same(state));
        expect(
          tester.widget<ListView>(_libraryListViews).itemExtent,
          isNull,
        );
      }

      await remove();
      await tester.pump(kAppFadeDuration ~/ 2);
      final collapsing = tester.getSize(libraryRow(nodes.first.path)).height;
      expect(collapsing, greaterThan(0));
      expect(collapsing, lessThan(LibraryLikeCardMetrics.rootTileHeight));
      rowTickers = false;
      await tester.pumpWidget(page());
      await service.undoPending();
      await tester.pump();
      await tester.pump(kAppFadeDuration + const Duration(milliseconds: 1));
      expect(tester.widget<ListView>(_libraryListViews).itemExtent, isNull);
      rowTickers = true;
      await tester.pumpWidget(page());
      await tester.pump();
      expect(tester.state(transition()), same(state));
      expect(tester.widget<ListView>(_libraryListViews).itemExtent, isNull);
      await tester.pump(kAppFadeDuration ~/ 2);
      expect(
        tester.getSize(libraryRow(nodes.first.path)).height,
        greaterThan(collapsing),
      );
      await tester.pump(kAppFadeDuration + const Duration(milliseconds: 1));
      await tester.pump();
      expect(tester.state(transition()), same(state));
      expect(
        tester.widget<ListView>(_libraryListViews).itemExtent,
        LibraryLikeCardMetrics.rootTileHeight,
      );
      await remove();
      await tester.pump(kAppFadeDuration + const Duration(milliseconds: 1));
      await service.commitPending();
      await tester.pump();
      expect(tester.widget<ListView>(_libraryListViews).itemExtent, isNull);
      expect(find.text('Motion 0', findRichText: true), findsNothing);
      tree = nodes.skip(1).toList();
      revision++;
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () =>
            tester.widget<ListView>(_libraryListViews)
                .childrenDelegate.estimatedChildCount == 2,
      );
      expect(
        tester.widget<ListView>(_libraryListViews).itemExtent,
        LibraryLikeCardMetrics.rootTileHeight,
      );
      tree = nodes;
      revision++;
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
      );
      expect(
        tester.widget<AnimatedReorderItem>(libraryRow(nodes.first.path)).key,
        isNot(same(oldKey)),
      );
      expect(
        tester.getSize(libraryRow(nodes.first.path)).height,
        LibraryLikeCardMetrics.rootTileHeight,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets('entering selection retains a collapsed library projection', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture(
      coverArtworkCacheService: _NoCoverArtworkCacheService(),
    );
    addTearDown(fixture.dispose);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final nodes = <LibraryNode>[
      for (var index = 0; index < 500; index++)
        TrackNode(
          testMusicTrack(
            name: 'Selection $index',
            path: '/selection/$index.mp3',
            groupKey: '/selection',
            groupTitle: 'Selection',
            isSingle: true,
          ),
        ),
    ];
    Widget page(bool selecting) => fixture.build(
      libraryRows(fixture, nodes, scroll, selecting: selecting),
    );
    await tester.pumpWidget(page(false));
    await _waitForLibraryProjection(
      tester,
      () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
    );
    final order = tester
        .widget<AnimatedReorder>(find.byType(AnimatedReorder))
        .order;
    final row = tester.element(libraryRow(nodes.first.path));

    await tester.pumpWidget(page(true));
    for (var index = 0; index < 20; index++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(
      tester.widget<AnimatedReorder>(find.byType(AnimatedReorder)).order,
      same(order),
    );
    expect(tester.element(libraryRow(nodes.first.path)), same(row));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'library fixed rows retain selection reorder and scroll anchors',
    (tester) async {
      setTestViewport(tester, const Size(450, 650));
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _NoCoverArtworkCacheService(),
      );
      addTearDown(fixture.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final nodes = List.generate(
        30,
        (index) => TrackNode(
          testMusicTrack(
            name: 'Anchor $index',
            path: '/fixed/anchor-$index.mp3',
            groupKey: '/fixed',
            groupTitle: 'Fixed',
            isSingle: true,
          ),
        ),
      );
      final store = BrowsePageStateStore();
      final selected = {PathMatcher.normalize(nodes[8].path)};
      final toggled = <LibraryNode>[];
      var tree = List<LibraryNode>.of(nodes);
      Widget page() => fixture.build(
        libraryRows(
          fixture,
          tree,
          scroll,
          selecting: true,
          selected: selected,
          toggle: toggled.add,
        ),
        overrides: [
          browsePageStateStoreProvider.overrideWithValue(store),
          libraryDetailForTargetProvider.overrideWith(
            (ref, target) async => AudioDetail.empty(target),
          ),
        ],
      );
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () => libraryRow(nodes.first.path).evaluate().isNotEmpty,
      );
      scroll.jumpTo(700);
      await tester.pump();
      final row = libraryRow(nodes[8].path);
      final state = tester.state(
        find.descendant(
          of: row,
          matching: find.byType(UndoableRemovalTransition),
        ),
      );
      tree = [...nodes.take(8), nodes[9], nodes[8], ...nodes.skip(10)];
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () => tester.widget<LibraryTreeItem>(
          find.descendant(
            of: libraryRow(nodes[8].path),
            matching: find.byType(LibraryTreeItem),
          ),
        ).index == 9,
      );
      await tester.pump(kAppMotionSlow);
      expect(
        tester.state(
          find.descendant(
            of: libraryRow(nodes[8].path),
            matching: find.byType(UndoableRemovalTransition),
          ),
        ),
        same(state),
      );
      final selectedItem = tester.widget<LibraryTreeItem>(
        find.descendant(
          of: libraryRow(nodes[8].path),
          matching: find.byType(LibraryTreeItem),
        ),
      );
      expect(selectedItem.isSelected, isTrue);
      selectedItem.onToggleSelect!();
      expect(toggled, [nodes[8]]);
      final anchor = store.stateFor('library');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await _waitForLibraryProjection(
        tester,
        () => libraryRow(nodes[8].path).evaluate().isNotEmpty,
      );
      expect(
        scroll.offset,
        closeTo((anchor['offset'] as num).toDouble(), 0.01),
      );
      expect(find.text('Anchor 8', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'library motion: reduced folder arrows reach their new state immediately',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final folder = FolderNode('Disc', '/library/Work/Disc', depth: 1)
          ..addChild(
            FolderNode('Nested', '/library/Work/Disc/Nested', depth: 2),
          );
        bool? expanded;
        await tester.pumpWidget(
          fixture.build(
            MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: ListView(
                children: [
                  LibraryTreeItem(
                    node: folder,
                    renderChildrenInline: false,
                    onFolderExpansionChanged: (_, value) => expanded = value,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Disc'));
        await tester.pump();
        expect(expanded, isTrue);
        final arrow = find.ancestor(
          of: find.byIcon(Icons.expand_more_rounded),
          matching: find.byType(RotationTransition),
        );
        expect(tester.widget<RotationTransition>(arrow).turns.value, 0.5);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'library motion: reduced scan stages replace text immediately',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        Widget page(FolderScanStage stage) => fixture.build(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: LibraryScanProgressFeedback(
              i18n: fixture.languageProvider,
              onCancel: () {},
              scanState: LibraryScanUiState(
                isScanning: true,
                isBackgroundScanning: false,
                source: 'Music',
                stage: stage,
                processed: 0,
                total: 1,
                foundCount: 0,
                duplicateCount: 0,
                failureCount: 0,
              ),
            ),
          ),
        );
        await tester.pumpWidget(page(FolderScanStage.preparing));
        await tester.pumpWidget(page(FolderScanStage.saving));
        await tester.pump();
        expect(
          find.textContaining(fixture.languageProvider.tr('scan_stage_preparing')),
          findsNothing,
        );
        expect(
          find.textContaining(fixture.languageProvider.tr('scan_stage_saving')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

  }

  testWidgets(
    'loaded folder rows share the content fade and do not replay when scrolled',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _NoCoverArtworkCacheService(),
      );
      addTearDown(fixture.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      const rootPath = '/library/loading-batch';
      final root = FolderNode('Loading batch', rootPath);
      final loaded = FolderNode('Loading batch', rootPath);
      loaded.addChildren(List.generate(40, (index) => TrackNode(testMusicTrack(
        name: 'Batch track $index',
        path: '$rootPath/$index.mp3',
        groupKey: rootPath,
        groupTitle: 'Loading batch',
      ))));
      var result = Completer<FolderNode?>();
      var listKey = const ValueKey('visible-folder-load');
      final browseState = BrowsePageStateStore()
        ..update('library', {'expanded': [PathMatcher.normalize(rootPath)]});
      var loads = 0;
      Widget buildList() => fixture.build(
        LibraryTreeList(
          key: listKey,
          tree: [root],
          structureRevision: 1,
          selectedPaths: const {},
          isSelectionMode: false,
          scrollController: scroll,
          i18n: fixture.languageProvider,
          topPadding: 0,
          bottomPadding: 0,
          cacheExtent: 0,
          physics: null,
          loadFolder: (_) { loads++; return result.future; },
          currentStructureRevision: () => 1,
          onLongPress: (_) {},
          onToggleSelect: (_) {},
        ),
        overrides: [browsePageStateStoreProvider.overrideWithValue(browseState)],
      );
      await tester.pumpWidget(buildList());
      await _waitForLibraryProjection(tester, () => loads == 1);
      expect(loads, 1);
      expect(tester.widget<ListView>(_libraryListViews).itemExtent, isNull);
      expect(find.text('Batch track 0'), findsNothing);
      // Finish route/scroll quiet windows before freezing time to measure the
      // first frame of the loaded rows' fade.
      await pumpUntilUiIdle(tester);
      result.complete(loaded);
      await _waitForLibraryProjection(
        tester,
        () => find.text('Batch track 0').evaluate().isNotEmpty,
      );
      expect(tester.widget<ListView>(_libraryListViews).itemExtent, isNull);
      Finder rowFade() => find.descendant(
        of: find.byType(LibraryTreeList, skipOffstage: false),
        matching: find.ancestor(
          of: find.text('Batch track 0', skipOffstage: false),
          matching: find.byType(FadeTransition, skipOffstage: false),
        ).first,
        skipOffstage: false,
      );
      expect(tester.widget<FadeTransition>(rowFade()).opacity.value, 0);
      final rowElement = tester.element(find.text('Batch track 0'));
      void expectCompletedFade(Finder finder) {
        final opacity = tester.widget<FadeTransition>(finder).opacity;
        expect(opacity.value, 1);
        expect(opacity, isA<AlwaysStoppedAnimation<double>>());
      }
      final halfFadeDuration = kAppFadeDuration ~/ 2;
      await tester.pump(halfFadeDuration);
      expect(
        tester.widget<FadeTransition>(rowFade()).opacity.value,
        closeTo(0.5, 0.05),
      );
      await tester.pump(
        kAppFadeDuration - halfFadeDuration +
            const Duration(milliseconds: 1),
      );
      expectCompletedFade(rowFade());
      expect(tester.element(find.text('Batch track 0')), same(rowElement));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      scroll.jumpTo(0);
      await tester.pump();
      expect(find.text('Batch track 0'), findsOneWidget);
      expectCompletedFade(rowFade());
      await tester.pumpWidget(buildList());
      expect(loads, 1);
      expectCompletedFade(rowFade());

      result = Completer<FolderNode?>();
      listKey = const ValueKey('covered-folder-load');
      await tester.pumpWidget(buildList());
      await _waitForLibraryProjection(tester, () => loads == 2);
      expect(loads, 2);
      final navigator = Navigator.of(tester.element(find.byType(LibraryTreeList)));
      unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Covering page')),
      )));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      result.complete(loaded);
      await tester.pump();
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _waitForLibraryProjection(
        tester,
        () => find.text('Batch track 0').evaluate().isNotEmpty,
      );
      expectCompletedFade(rowFade());
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Batch track 0'), findsOneWidget);
      expectCompletedFade(rowFade());
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final displayMode in WorkLibraryDisplayMode.values) {
    testWidgets(
      'Windows library wheel moves hover to the card under a stationary mouse in $displayMode',
      (tester) async {
        setTestViewport(tester, const Size(1280, 1000));
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
          configureSettingsRepository: (settings) =>
              settings.workLibraryDisplayMode = displayMode,
        );
        addTearDown(fixture.dispose);
        fixture.library.addTracks([
          // Keep the compact six-column grid scrollable after layout settles.
          for (var i = 0; i < 150; i++)
            testMusicTrack(
              name: 'Hover track ${i.toString().padLeft(2, '0')}',
              path: '/library/hover-$i.mp3',
              groupKey: '',
              groupTitle: '',
              isSingle: true,
            ),
        ], persist: false);
        fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

        await tester.pumpWidget(fixture.build(const LibraryTab()));
        await pumpUntilLibraryTreeReady(tester, fixture.library);
        await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
        final cards = find.byType(LibraryTreeItem);
        await pumpUntilFound(tester, cards);
        await tester.pumpAndSettle();

        final first = cards.first;
        final firstRect = tester.getRect(first);
        final next = find.byWidget(
          cards.evaluate().map((element) => element.widget).firstWhere((card) {
            final rect = tester.getRect(find.byWidget(card));
            return rect.left == firstRect.left && rect.top > firstRect.top;
          }),
        );
        final firstCard = tester.widget<LibraryTreeItem>(first);
        expect(firstCard.displayMode, displayMode);
        final original = find.byWidget(firstCard);
        final delta = tester.getTopLeft(next).dy - firstRect.top;
        final position = Offset(firstRect.left + 10, firstRect.center.dy);

        BuildContext entryContext(Finder card) => tester.element(
          find.descendant(of: card, matching: find.byType(AppEntryInkWell)),
        );
        bool isHighlighted(Finder card) {
          final dynamic material = Material.of(entryContext(card));
          final features = material.debugInkFeatures as List<InkFeature>?;
          return features?.whereType<InkHighlight>().isNotEmpty ?? false;
        }

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: position);
        await tester.pumpAndSettle();
        expect(isHighlighted(original), isTrue);
        expect(isHighlighted(next), isFalse);

        await tester.sendEventToBinding(
          PointerScrollEvent(position: position, scrollDelta: Offset(0, delta)),
        );
        await tester.pump();
        for (
          var frame = 0;
          frame < 10 && !tester.getRect(next).contains(position);
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(tester.getRect(next).contains(position), isTrue);
        expect(
          ScrollActivityGate.isScrollingWithoutDependencyOf(entryContext(next)),
          isTrue,
        );
        expect(isHighlighted(original), isFalse);
        expect(isHighlighted(next), isTrue);

        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 160));
        expect(
          ScrollActivityGate.isScrollingWithoutDependencyOf(entryContext(next)),
          isFalse,
        );
        expect(isHighlighted(next), isTrue);
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        expect(isHighlighted(next), isFalse);
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kWindowsPlatform,
    );
  }

  testWidgets(
    'Windows scrollbar starts below the page header',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      void expectTrackBelowHeader() {
        final headerBottom = tester
            .getBottomLeft(find.byType(TopPageHeader))
            .dy;
        final paints = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.foregroundPainter is ScrollbarPainter,
        );
        expect(paints, findsWidgets);
        for (final element in paints.evaluate()) {
          final painter =
              (element.widget as CustomPaint).foregroundPainter!
                  as ScrollbarPainter;
          final top = tester.getTopLeft(find.byWidget(element.widget)).dy;
          expect(
            top + painter.padding.resolve(TextDirection.ltr).top,
            greaterThanOrEqualTo(headerBottom),
          );
        }
      }

      expectTrackBelowHeader();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: kWindowsPlatform,
  );

  testWidgets('top page header tolerates transient multiple scroll positions', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final languageProvider = fixture.languageProvider;
    final controller = ScrollController();

    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildAppRuntimeTestApp(
        runtimeGraph: runtimeGraph,
        languageProvider: languageProvider,
        child: Stack(
          children: [
            ListView(controller: controller, children: const [SizedBox()]),
            ListView(controller: controller, children: const [SizedBox()]),
            TopPageHeader(title: 'Library', collapseController: controller),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('top page header with topCapsule only hides capsule on scroll', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildAppRuntimeTestApp(
        runtimeGraph: fixture.runtimeGraph,
        languageProvider: fixture.languageProvider,
        child: Stack(
          children: [
            ListView.builder(
              controller: controller,
              itemCount: 80,
              itemBuilder: (context, index) => const SizedBox(height: 48),
            ),
            TopPageHeader(
              topCapsuleTitle: 'Library',
              topCapsuleData: '10 works  20 tracks',
              title: 'Library Title',
              trailing: IconButton(
                key: const ValueKey('top_page_header_trailing'),
                onPressed: () {},
                icon: const Icon(Icons.more_horiz),
              ),
              collapseController: controller,
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final initialHeaderHeight = tester
        .getSize(find.byType(TopPageHeader))
        .height;
    expect(find.byType(HeaderTopCapsule), findsOneWidget);
    expect(find.text('Library Title'), findsOneWidget);
    final trailingBeforeScroll = tester.getRect(
      find.byKey(const ValueKey('top_page_header_trailing')),
    );

    controller.jumpTo(100);
    await tester.pump();

    final scrolledHeaderHeight = tester
        .getSize(find.byType(TopPageHeader))
        .height;
    expect(scrolledHeaderHeight, lessThan(initialHeaderHeight));

    final capsuleIgnore = find
        .ancestor(
          of: find.byType(HeaderTopCapsule),
          matching: find.byType(IgnorePointer),
        )
        .first;
    expect(tester.widget<IgnorePointer>(capsuleIgnore).ignoring, isTrue);
    final dynamic capsuleOpacity = tester.renderObject(capsuleIgnore).parent!;
    expect(capsuleOpacity.opacity, 0.0);

    expect(find.text('Library Title'), findsOneWidget);
    final trailingAfterScroll = tester.getRect(
      find.byKey(const ValueKey('top_page_header_trailing')),
    );
    expect(trailingAfterScroll.size, trailingBeforeScroll.size);
  });

  testWidgets('unloaded library reuses ASMR-style skeleton cards', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();

    final skeletonCards = find.byType(LibraryLikeSkeletonCard);
    expect(skeletonCards, findsAtLeastNWidgets(1));
    expect(
      tester.getSize(skeletonCards.first).height,
      LibraryLikeCardMetrics.rootTileHeight,
    );
    expect(find.byType(AppPageContentTransition), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('library and ASMR skeleton cards omit expand placeholders', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: kResponsiveLibraryCardMinWidth,
              child: LibraryLikeSkeletonCard(),
            ),
          ),
        ),
      ),
    );
    final card = find.byType(LibraryLikeSkeletonCard);
    final playPlaceholder = find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ShimmerContainer &&
            widget.width == 25 &&
            widget.height == 25,
      ),
    );
    final expandPlaceholder = find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ShimmerContainer &&
            widget.width == 16 &&
            widget.height == 16,
      ),
    );
    expect(playPlaceholder, findsNothing);
    expect(expandPlaceholder, findsNothing);
  });

  testWidgets('empty library card is centered in the available content area', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    fixture.library.syncPresentationState(isInitialized: true);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await tester.pump();

    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('library_empty_state_card')),
    );
    final headerBottom = tester.getBottomLeft(find.byType(TopPageHeader)).dy;
    final emptyCardRect = tester.getRect(
      find.byKey(const ValueKey('library_empty_state_card')),
    );
    final viewportHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final topGap = emptyCardRect.top - headerBottom;
    final bottomGap = viewportHeight - 16 - emptyCardRect.bottom;
    expect(topGap, greaterThanOrEqualTo(0));
    expect(
      topGap,
      closeTo(bottomGap + AppPageHeaderMetrics.firstContentSpacing, 1),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final mountedInBackground in [false, true]) {
      testWidgets(
        'library startup refresh waits for foreground idle on $platform '
        '(mounted in background: $mountedInBackground)',
        (tester) async {
          final fixture = AppRuntimeWidgetTestFixture();
          addTearDown(fixture.dispose);
          final binding = tester.binding;
          binding.handleAppLifecycleStateChanged(
            mountedInBackground
                ? AppLifecycleState.paused
                : AppLifecycleState.resumed,
          );
          addTearDown(() {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          });
          fixture.library.syncPresentationState(isInitialized: true);
          await tester.pumpWidget(fixture.build(const LibraryTab()));
          await tester.pump(const Duration(milliseconds: 300));
          binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump(const Duration(seconds: 3));
          final operations = fixture.uiOperationService;
          int refreshId() => operations
              .operationFor(UiOperationScope.libraryRefresh)
              .operationId;
          expect(refreshId(), 0);

          final interaction = UiInteractionCoordinator.instance;
          final source = Object();
          interaction.beginInteraction(source);
          interaction.endInteraction(source);
          await tester.pump(const Duration(seconds: 3));
          expect(refreshId(), 0);

          interaction.beginInteraction(source);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump(const Duration(seconds: 3));
          expect(refreshId(), 0);
          interaction.endInteraction(source);
          await tester.pump(interaction.idleDelay);
          await tester.pump(const Duration(milliseconds: 499));
          expect(refreshId(), 0);
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pump();
          final completedRefreshId = refreshId();
          expect(completedRefreshId, greaterThan(0));
          expect(operations.isBusy(UiOperationScope.libraryRefresh), isFalse);

          binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump(const Duration(seconds: 3));
          expect(refreshId(), completedRefreshId);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('library shows persisted cards before startup scan completes', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    mockMethodChannel(fileCacheChannel, (call) async {
          return <String, Object?>{'ok': true, 'value': null};
        });
    runtimeGraph.library.addWatchedFolder('/library', notify: false);
    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: 'Partially loaded work',
          path: '/library/work/track.mp3',
          groupKey: '/library/work/track.mp3',
          groupTitle: 'Partially loaded work',
          isSingle: true,
        ),
        testMusicTrack(
          name: 'Second loaded work',
          path: '/library/work-2/track.mp3',
          groupKey: '/library/work-2/track.mp3',
          groupTitle: 'Second loaded work',
          isSingle: true,
        ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
    final scanGeneration = runtimeGraph.library.tryBeginScan(source: 'Music');
    runtimeGraph.library.setScanProgress(
      generation: scanGeneration,
      stage: FolderScanStage.enumerating,
      processed: 1,
      total: 10,
      foundCount: 1,
    );

    await tester.pumpWidget(
      fixture.build(
        const MobileOverlayInset(bottomInset: 132, child: LibraryTab()),
      ),
    );
    await tester.pump();

    await pumpUntilFound(
      tester,
      find.text('Partially loaded work', findRichText: true),
    );

    final workTitle = find.text('Partially loaded work', findRichText: true);
    final workCard = tester.widget<Material>(
      find.ancestor(of: workTitle, matching: find.byType(Material)).first,
    );
    expect(workCard.color, Colors.transparent);
    expect(workCard.elevation, 0);
    expect(workCard.shadowColor, Colors.transparent);
    expect(workCard.surfaceTintColor, Colors.transparent);
    expect(workCard.type, MaterialType.canvas);
    expect(workCard.clipBehavior, Clip.none);
    expect(workCard.shape, isNull);
    final swipeCard = tester.widget<SwipeRevealCard>(
      find
          .ancestor(of: workTitle, matching: find.byType(SwipeRevealCard))
          .first,
    );
    expect((swipeCard.shape as RoundedRectangleBorder).side, BorderSide.none);
    final libraryList = tester.widget<ListView>(
      find.byKey(const PageStorageKey<String>('library_list')),
    );
    final listPadding = libraryList.padding!.resolve(TextDirection.ltr);
    expect(listPadding.left, LibraryLikeCardMetrics.listHorizontalPadding);
    expect(listPadding.right, LibraryLikeCardMetrics.listHorizontalPadding);
    expect(listPadding.bottom, 148);
    final libraryCards = find.descendant(
      of: find.byKey(const PageStorageKey<String>('library_list')),
      matching: find.byWidgetPredicate(
        (widget) => widget is LibraryTreeItem,
      ),
    );
    expect(libraryCards, findsNWidgets(2));
    expect(
      tester.getBottomLeft(libraryCards.at(0)).dy,
      closeTo(tester.getTopLeft(libraryCards.at(1)).dy, 0.01),
    );
    expect(libraryList.physics, isA<AlwaysScrollableScrollPhysics>());
    expect(
      libraryList.physics?.parent,
      isA<GlassRefreshIndicatorScrollPhysics>(),
    );
    expect(
      tester.widget<GlassRefreshIndicator>(
        find.byType(GlassRefreshIndicator),
      ).lockChildWhileRefreshing,
      isTrue,
    );

    await tester.pump(const Duration(milliseconds: 450));
    await pumpUntilUiIdle(tester);
    final cardTop = tester.getTopLeft(libraryCards.at(0)).dy;
    // The scan progress overlay covers the middle of these compact cards.
    final pull = await tester.startGesture(
      tester.getTopRight(libraryCards.first) + const Offset(-2, 24),
    );
    await pull.moveBy(const Offset(0, 20));
    await tester.pump();
    await pull.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(tester.getTopLeft(libraryCards.at(0)).dy, cardTop);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    await pull.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(tester.getTopLeft(libraryCards.at(0)).dy, cardTop);
    expect(libraryList.controller?.offset, 0);
    await pull.up();
    await tester.pump(const Duration(milliseconds: 500));

    final refreshGeneration = runtimeGraph.library.tryBeginScan(
      source: 'Pull to refresh',
    );
    runtimeGraph.library.setScanProgress(
      generation: refreshGeneration,
      stage: FolderScanStage.enumerating,
      processed: 1,
      total: 10,
      foundCount: 1,
    );
    await tester.pump();

    expect(find.byType(LibraryLikeSkeletonCard), findsNothing);
    expect(
      find.text('Partially loaded work', findRichText: true),
      findsOneWidget,
    );
    runtimeGraph.library.finishScan(refreshGeneration);
    await finishLibraryTest(tester, fixture);
  });

  testWidgets('wide library lays cards out from left to right', (
    WidgetTester tester,
  ) async {
    setTestViewport(tester, const Size(1200, 800));
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    runtimeGraph.library.addWatchedFolder('/library', notify: false);
    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: 'First wide work',
          path: '/library/first/track.mp3',
          groupKey: '/library/first/track.mp3',
          groupTitle: 'First wide work',
          isSingle: true,
        ),
        testMusicTrack(
          name: 'Second wide work',
          path: '/library/second/track.mp3',
          groupKey: '/library/second/track.mp3',
          groupTitle: 'Second wide work',
          isSingle: true,
        ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await pumpUntilFound(
      tester,
      find.text('First wide work', findRichText: true),
    );
    await tester.pumpAndSettle();

    final first = libraryRow('/library/first/track.mp3');
    final second = libraryRow('/library/second/track.mp3');
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(
      tester.getTopLeft(first).dy,
      closeTo(tester.getTopLeft(second).dy, 1),
    );
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
    await finishLibraryTest(tester, fixture);
  });

  testWidgets('library cover lookups continue while scrolling', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final interactionSource = Object();
    addTearDown(() {
      UiInteractionCoordinator.instance.cancelInteraction(interactionSource);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(fileCacheChannel, null);
    });

    const folderPath = '/library/deferred-cover';
    runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: 'Deferred cover',
          path: '$folderPath/track.mp3',
          groupKey: '$folderPath/track.mp3',
          groupTitle: 'Deferred cover',
          isSingle: true,
        ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
    await tester.runAsync(
      () => runtimeGraph.library.snapshotCacheService.cardSnapshot(
        onCommitted: () {},
      ),
    );
    UiInteractionCoordinator.instance.beginInteraction(interactionSource);

    var trackCoverLookups = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(fileCacheChannel, (call) async {
          if (call.method == FileCacheMethod.resolveTrackCover) {
            trackCoverLookups++;
          }
          return <String, Object?>{'ok': true, 'value': null};
        });

    await tester.pumpWidget(
      fixture.build(
        LibraryTrackCoverThumbnail(track: runtimeGraph.library.library.single),
      ),
    );
    for (var i = 0; i < 200 && trackCoverLookups == 0; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }

    expect(trackCoverLookups, greaterThan(0));
    expect(UiInteractionCoordinator.instance.isInteracting, isTrue);
    UiInteractionCoordinator.instance.cancelInteraction(interactionSource);
  });

  testWidgets(
    'known library and session covers decode during drag and reuse images after recycling',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('interaction_card_cover_'),
      ))!;
      addTearDown(() async {
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
        } on FileSystemException {
          // Windows can briefly retain file handles in the image decoder.
        }
      });
      final coverPath = '${directory.path}${Platform.pathSeparator}cover.png';
      final track = testMusicTrack(
        name: 'Known cover',
        path: '${directory.path}${Platform.pathSeparator}track.mp3',
        groupKey: directory.path,
        groupTitle: 'Known cover',
      );
      await tester.runAsync(() async {
        await File(coverPath).writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
            '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
        await fixture.runtimeGraph.library.setFolderManualCover(
          directory.path,
          coverPath,
        );
      });
      final session = fixture.runtimeGraph.playback.createTrackSession(
        track,
        customQueueTracks: [track],
      );
      addTearDown(session.shutdown);
      final surfaces = <Widget>[
        LibraryCoverThumbnail(folderPath: directory.path),
        LibraryTrackCoverThumbnail(track: track),
        SessionCoverThumbnail(
          sessionId: session.id,
          track: track,
          coverCacheWidth: 600,
        ),
        SessionHeroArtwork(
          session: PlaybackSessionSnapshot.fromRuntime(session),
          height: 180,
          track: track,
          coverPathFuture: SynchronousFuture(coverPath),
          initialCoverPath: coverPath,
        ),
      ];
      final interaction = Object();
      addTearDown(() {
        UiInteractionCoordinator.instance.cancelNavigation(interaction);
      });
      for (final surface in surfaces) {
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        UiInteractionCoordinator.instance.beginNavigation(interaction);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        Widget page() => fixture.build(
          ScrollActivityGate(
            child: SizedBox(
              width: 240,
              height: 180,
              child: ListView.builder(
                controller: scrollController,
                itemExtent: 180,
                itemCount: 100,
                itemBuilder: (_, index) =>
                    index == 0 ? surface : const SizedBox.shrink(),
              ),
            ),
          ),
        );
        await tester.pumpWidget(page());
        await tester.pump();
        final artwork = tester.widget<AsyncLocalCoverImage>(
          find.byType(AsyncLocalCoverImage),
        );
        final coverProvider = resizeFileImageIfNeeded(
          path: coverPath,
          cacheWidth: artwork.cacheWidth,
          cacheHeight: artwork.cacheHeight,
          useDefaultCacheWidth: artwork.useDefaultCacheWidth,
        );
        final imageKey = await coverProvider.obtainKey(ImageConfiguration.empty);
        final coverImage = find.byWidgetPredicate(
          (widget) => widget is Image && widget.image == coverProvider,
        );
        final decodedCover = find.descendant(
          of: coverImage,
          matching: find.byType(RawImage),
        );
        expect(
          tester
              .widget<AsyncLocalCoverImage>(find.byType(AsyncLocalCoverImage))
              .initialPath,
          coverPath,
          reason: '${surface.runtimeType} must exercise a known file path',
        );
        expect(coverImage, findsNothing);
        expect(
          PaintingBinding.instance.imageCache.statusForKey(imageKey).tracked,
          isFalse,
        );
        UiInteractionCoordinator.instance.cancelNavigation(interaction);
        final gesture = await tester.startGesture(
          tester.getCenter(_libraryListViews),
        );
        await gesture.moveBy(const Offset(0, -40));
        await tester.pump();
        for (var tick = 0; tick < 100; tick++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          // The loading artwork also contains a decoded RawImage (app icon).
          // Wait for the requested cover rather than accepting that placeholder.
          if (PaintingBinding.instance.imageCache
              .statusForKey(imageKey)
              .keepAlive) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(tester.widget<RawImage>(decodedCover).image, isNotNull);
        expect(UiInteractionCoordinator.instance.isInteracting, isTrue);
        await gesture.up();
        await tester.pumpAndSettle();
        final warmedImage = tester
            .widget<RawImage>(decodedCover)
            .image!
            .clone();
        addTearDown(warmedImage.dispose);
        final originalElement = tester.element(
          find.byType(AsyncLocalCoverImage),
        );
        scrollController.jumpTo(9000);
        await tester.pump();
        expect(originalElement.mounted, isFalse);
        expect(find.byType(AsyncLocalCoverImage), findsNothing);
        expect(
          PaintingBinding.instance.imageCache.statusForKey(imageKey).keepAlive,
          isTrue,
        );
        UiInteractionCoordinator.instance.beginNavigation(interaction);
        scrollController.jumpTo(0);
        await tester.pump();
        expect(
          decodedCover,
          findsOneWidget,
          reason:
              '${surface.runtimeType} must reuse the decoded cover on return',
        );
        expect(tester.widget<RawImage>(decodedCover).image, isNotNull);
        expect(
          tester.widget<RawImage>(decodedCover).image!.isCloneOf(warmedImage),
          isTrue,
        );
        UiInteractionCoordinator.instance.cancelNavigation(interaction);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      releaseRetainedCoverImages();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await finishLibraryTest(tester, fixture);
    },
    variant: kBothPlatforms,
  );

  for (final resolution in [
    CoverImageResolution.balanced,
    CoverImageResolution.original,
  ]) {
    testWidgets(
      'library and playlist entries reuse warmed covers on detail entry at ${resolution.name}',
      (WidgetTester tester) async {
        addTearDown(releaseRetainedCoverImages);
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize =
            defaultTargetPlatform == TargetPlatform.windows
            ? const Size(2560, 1600)
            : const Size(1000, 1800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final fixture = AppRuntimeWidgetTestFixture(
          configureSettingsRepository: (settings) {
            settings.coverImageResolution = resolution;
            settings.syncSlice();
          },
        );
        addTearDown(fixture.dispose);
        final folder = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('shared_library_cover_'),
        ))!;
        addTearDown(() async {
          PaintingBinding.instance.imageCache
            ..clear()
            ..clearLiveImages();
          if (await folder.exists()) await folder.delete(recursive: true);
        });
        final trackPath = '${folder.path}${Platform.pathSeparator}track.mp3';
        final coverPath = '${folder.path}${Platform.pathSeparator}cover.png';
        final track = testMusicTrack(
          name: 'Shared cover',
          path: trackPath,
          groupKey: folder.path,
          groupTitle: 'Shared cover',
        );
        await tester.runAsync(() async {
          await File(trackPath).writeAsBytes(const <int>[1]);
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawColor(Colors.blue, ui.BlendMode.src);
          final picture = recorder.endRecording();
          final image = await picture.toImage(600, 450);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await File(coverPath).writeAsBytes(bytes.buffer.asUint8List());
          image.dispose();
          picture.dispose();
          fixture.runtimeGraph.library.addWatchedFolder(
            folder.path,
            notify: false,
          );
          fixture.runtimeGraph.library.addTracks([track], persist: false);
          await fixture.runtimeGraph.library.setFolderManualCover(
            folder.path,
            coverPath,
          );
          await fixture.runtimeGraph.library.saveAudioDetail(
            AudioDetail.empty(
              AudioDetailTarget.libraryRootFolder(folder.path),
            ).copyWith(workTitle: 'Metadata Work Title'),
          );
          await fixture.runtimeGraph.library.flushPendingPersistence();
        });
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
        );

        await tester.pumpWidget(fixture.build(const LibraryTab()));
        await tester.pump();
        await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
        await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
        await pumpUntilFound(tester, find.text('Metadata Work Title'));
        await tester.runAsync(
          () => fixture.settings.setWorkNameDisplay(WorkNameDisplay.folderName),
        );
        await tester.pump();
        expect(
          find.text(folder.path.split(Platform.pathSeparator).last),
          findsOneWidget,
        );
        await tester.runAsync(
          () => fixture.settings.setWorkNameDisplay(WorkNameDisplay.workTitle),
        );
        await tester.pump();
        expect(find.text('Metadata Work Title'), findsOneWidget);
        final cardSurface = find.byType(AsyncLocalCoverImage).first;
        final card = tester.widget<AsyncLocalCoverImage>(cardSurface);
        expect(card.initialPath, isNotNull);
        expect(card.cacheWidth, 256);
        final cardProvider = resizeFileImageIfNeeded(
          path: card.initialPath!,
          cacheWidth: card.cacheWidth,
          cacheHeight: card.cacheHeight,
          useDefaultCacheWidth: card.useDefaultCacheWidth,
        );
        final cardKey = await cardProvider.obtainKey(ImageConfiguration.empty);
        // The visible card may have started its decode in the test's fake
        // zone. Keep pumping that zone before precacheImage awaits its stream.
        await pumpUntilFound(
          tester,
          find.descendant(
            of: cardSurface,
            matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image?.width == 256,
            ),
          ),
        );
        await tester.runAsync(
          () => precacheImage(cardProvider, tester.element(cardSurface)),
        );
        await pumpAndSettleWithAsync(tester);
        final cardImage = tester
            .widget<RawImage>(
              find.descendant(of: cardSurface, matching: find.byType(RawImage)),
            )
            .image!
            .clone();
        addTearDown(cardImage.dispose);
        expect(cardImage.width, 256);

        await tester.tap(find.byType(LibraryTreeItem).first);
        final detailSurface = find.descendant(
          of: find.byType(WorkDetailPage, skipOffstage: false),
          matching: find.byType(AsyncLocalCoverImage, skipOffstage: false),
          skipOffstage: false,
        );
        // Dispatch and route preparation need separate frames, without elapsed
        // animation time or an opportunity for a new file decode to complete.
        for (
          var frame = 0;
          frame < 12 && detailSurface.evaluate().isEmpty;
          frame++
        ) {
          await tester.pump();
        }
        expect(detailSurface, findsOneWidget);
        final detailFrames = find.descendant(
          of: detailSurface,
          matching: find.byType(RawImage, skipOffstage: false),
          skipOffstage: false,
        );
        expect(
          tester.widget<RawImage>(detailFrames).image!.isCloneOf(cardImage),
          isTrue,
        );
        expect(
          find.descendant(
            of: detailSurface,
            matching: find.byType(CoverLoadingArtwork),
          ),
          findsNothing,
        );
        await pumpUntilFound(tester, find.byType(WorkDetailPage));
        await pumpUntilNotFound(
          tester,
          find.byKey(
            const ValueKey('work_detail_entries_skeleton'),
            skipOffstage: false,
          ),
        );
        await pumpAndSettleWithAsync(tester);
        for (var tick = 0; tick < 100; tick++) {
          if (tester.widget<RawImage>(detailFrames).image?.width == 600) break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(tester.widget<RawImage>(detailFrames).image!.width, 600);
        final detailImage = tester
            .widget<RawImage>(detailFrames)
            .image!
            .clone();
        addTearDown(detailImage.dispose);
        final detail = tester.widget<LocalCoverImage>(
          find.descendant(
            of: detailSurface,
            matching: find.byType(LocalCoverImage),
          ),
        );
        expect(detail.path, card.initialPath);
        final detailKey = await resizeFileImageIfNeeded(
          path: detail.path!,
          cacheWidth: coverCacheWidth(
            resolution: fixture.settings.coverImageResolution,
            cacheWidth: detail.cacheWidth,
            useDefaultCacheWidth: detail.useDefaultCacheWidth,
          ),
          cacheHeight: detail.cacheHeight,
          useDefaultCacheWidth: false,
        ).obtainKey(ImageConfiguration.empty);
        expect(detailKey, isNot(cardKey));
        expect(
          coverCacheWidth(
            resolution: resolution,
            cacheWidth: detail.cacheWidth,
            useDefaultCacheWidth: detail.useDefaultCacheWidth,
          ),
          coverCacheWidthForResolution(resolution),
        );
        Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
        await pumpAndSettleWithAsync(tester);
        expect(
          find.descendant(
            of: find.byType(AsyncLocalCoverImage).first,
            matching: find.byType(RawImage),
          ),
          findsOneWidget,
        );

        final session = fixture.runtimeGraph.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        );
        addTearDown(session.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [session],
          playingSessionCount: 0,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await pumpAndSettleWithAsync(tester);
        final playlistCard = tester.widget<AsyncLocalCoverImage>(
          find.byType(AsyncLocalCoverImage).first,
        );
        expect(playlistCard.initialPath, card.initialPath);
        final playlistKey = await resizeFileImageIfNeeded(
          path: playlistCard.initialPath!,
          cacheWidth: playlistCard.cacheWidth,
          cacheHeight: playlistCard.cacheHeight,
          useDefaultCacheWidth: playlistCard.useDefaultCacheWidth,
        ).obtainKey(ImageConfiguration.empty);
        expect(playlistCard.cacheWidth, 128);
        expect(playlistKey, isNot(cardKey));
        unawaited(
          Navigator.of(
            tester.element(find.byType(PlaylistTab)),
          ).push(buildSessionDetailRoute(sessionId: session.id)),
        );
        final playbackArtwork = find.byKey(
          ValueKey<String>('artwork_${session.id}'),
          skipOffstage: false,
        );
        for (
          var frame = 0;
          frame < 12 && playbackArtwork.evaluate().isEmpty;
          frame++
        ) {
          await tester.pump();
        }
        expect(
          tester
              .widget<RawImage>(
                find.descendant(
                  of: playbackArtwork,
                  matching: find.byType(RawImage, skipOffstage: false),
                  skipOffstage: false,
                ),
              )
              .image!
              .isCloneOf(detailImage),
          isTrue,
        );
        expect(
          find.descendant(
            of: playbackArtwork,
            matching: find.byType(CoverLoadingArtwork),
          ),
          findsNothing,
        );
        await pumpAndSettleWithAsync(tester);
        final playbackCover = tester.widget<AsyncLocalCoverImage>(
          find.descendant(
            of: playbackArtwork,
            matching: find.byType(AsyncLocalCoverImage),
          ),
        );
        expect(
          coverCacheWidth(
            resolution: resolution,
            cacheWidth: playbackCover.cacheWidth,
            useDefaultCacheWidth: playbackCover.useDefaultCacheWidth,
          ),
          coverCacheWidthForResolution(resolution),
        );
        Navigator.of(tester.element(playbackArtwork)).pop();
        await pumpAndSettleWithAsync(tester);
        await tester.pumpWidget(const SizedBox.shrink());
        if (defaultTargetPlatform == TargetPlatform.windows) {
          PaintingBinding.instance.imageCache.clear();
        }
        await tester.pumpWidget(fixture.build(const LibraryTab()));
        await pumpUntilFound(tester, find.byType(AsyncLocalCoverImage));
        expect(
          find.descendant(
            of: find.byType(AsyncLocalCoverImage).first,
            matching: find.byType(RawImage),
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'Windows library thumbnails update decode size with DPI and display width',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1000, 1800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.runtimeGraph.library.addTracks(
        [
          testMusicTrack(
            name: 'Windows cover',
            path: 'C:/music/track.mp3',
            groupKey: 'C:/music',
            groupTitle: 'Windows cover',
          ),
        ],
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      // The direct thumbnail below must reuse a completed lookup; SQLite I/O
      // started inside the widget fake clock can otherwise outlive this test.
      await tester.runAsync(
        () => fixture.runtimeGraph.library.coverArtworkCacheService
            .futureForFolder('C:/music'),
      );

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
      await pumpUntilFound(tester, find.byType(AsyncLocalCoverImage));
      final cover = tester.widget<AsyncLocalCoverImage>(
        find.byType(AsyncLocalCoverImage).first,
      );
      expect(cover.cacheWidth, 256);
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1500, 2700);
      await tester.pump();
      expect(
        tester.widget<AsyncLocalCoverImage>(
          find.byType(AsyncLocalCoverImage).first,
        ).cacheWidth,
        384,
      );
      await tester.pumpWidget(
        fixture.build(
          const LibraryCoverThumbnail(folderPath: 'C:/music', width: 150),
        ),
      );
      await tester.pump();
      expect(
        tester.widget<AsyncLocalCoverImage>(
          find.byType(AsyncLocalCoverImage).first,
        ).cacheWidth,
        512,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets('library folder expansion does not collide with list storage', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final libraryService = fixture.libraryService;

    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: 'Stored track',
          path: '/library/root/stored.mp3',
          groupKey: '/library/root',
          groupTitle: 'Root',
        ),
      ],
      persist: false,
    );
    libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
    await pumpUntilFound(tester, find.byType(LibraryTreeItem));

    expect(tester.takeException(), isNull);
    expect(find.byType(LibraryTreeItem), findsOneWidget);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets(
    'deep library folders navigate through hierarchy in WorkDetailPage',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const rootPath = '/library/deep';
      await tester.runAsync(() async {
        fixture.runtimeGraph.library.addWatchedFolder(rootPath, notify: false);
        fixture.runtimeGraph.library.addTracks(<MusicTrack>[
          testMusicTrack(
            name: 'Deep track',
            path: '$rootPath/Disc/Chapter/deep.mp3',
            groupKey: rootPath,
            groupTitle: 'Deep work',
          ),
        ], persist: false);
        await fixture.runtimeGraph.library.flushPendingPersistence();
      });
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.tap(find.byType(LibraryTreeItem).first);
      await pumpUntilFound(tester, find.byType(WorkDetailPage));
      await pumpUntilNotFound(
        tester,
        find.byKey(
          const ValueKey('work_detail_entries_skeleton'),
          skipOffstage: false,
        ),
      );
      final disc = find.text('Disc', findRichText: true, skipOffstage: false);
      await pumpUntilFound(tester, disc);
      await tester.ensureVisible(disc);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disc', findRichText: true));
      final chapter = find.text('Chapter', findRichText: true);
      await pumpUntilFound(tester, chapter);
      await tester.pumpAndSettle();
      await tester.ensureVisible(chapter);
      await tester.tap(chapter);
      await pumpUntilFound(tester, find.text('Deep track', findRichText: true));
      expect(find.text('Deep track', findRichText: true), findsOneWidget);
    },
  );

  testWidgets('content URI roots lazily expose their audio rows', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    const rootPath =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR';
    const trackPath =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR/'
        'document/primary%3AASMR%2Fcontent-track.mp3';
    await tester.runAsync(() async {
      fixture.runtimeGraph.library.addWatchedFolder(rootPath, notify: false);
      fixture.runtimeGraph.library.addTracks(<MusicTrack>[
        testMusicTrack(
          name: 'Content track',
          path: trackPath,
          groupKey: rootPath,
          groupTitle: 'Content work',
        ),
      ], persist: false);
      await fixture.runtimeGraph.library.flushPendingPersistence();
    });
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
    await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
    expect(find.text('Content track', findRichText: true), findsNothing);

    await tester.tap(find.byType(LibraryTreeItem).first);
    await pumpUntilFound(tester, find.byType(WorkDetailPage));
    final contentTrack = find.text(
      'Content track',
      findRichText: true,
      skipOffstage: false,
    );
    await pumpUntilFound(tester, contentTrack);
    await tester.ensureVisible(contentTrack);
    await pumpAndSettleWithAsync(tester);
    expect(find.text('Content track', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large expanded folders only build visible track rows', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    const folderPath = '/library/large-folder';
    final tracks = List<MusicTrack>.generate(
      2000,
      (index) => testMusicTrack(
        name: 'Lazy track ${index.toString().padLeft(4, '0')}',
        path: '$folderPath/track-$index.mp3',
        groupKey: folderPath,
        groupTitle: 'Large folder',
      ),
      growable: false,
    );
    await tester.runAsync(() async {
      runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
      runtimeGraph.library.addTracks(tracks, persist: false);
      await runtimeGraph.library.flushPendingPersistence();
    });
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
    await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));

    final expansionStopwatch = Stopwatch()..start();
    await tester.tap(find.byType(LibraryTreeItem).first);
    await pumpUntilFound(tester, find.byType(WorkDetailPage));
    final firstTrack = find.text(
      'Lazy track 0000',
      findRichText: true,
      skipOffstage: false,
    );
    await pumpUntilFound(tester, firstTrack);
    await tester.ensureVisible(firstTrack);
    await pumpAndSettleWithAsync(tester);
    expect(find.text('Lazy track 0000', findRichText: true), findsOneWidget);
    expansionStopwatch.stop();

    final builtRows = find.textContaining('Lazy track', findRichText: true);
    expect(
      builtRows.evaluate().length,
      lessThan(100),
      reason: 'Opening a large folder must not build every track at once',
    );
    debugPrint(
      'large_folder_expand '
      'firstRowsMs=${expansionStopwatch.elapsedMilliseconds} '
      'builtRows=${builtRows.evaluate().length} totalRows=${tracks.length}',
    );
    await tester.pump();
    await tester.pump(kAppMotionFast);

    final detailScrollable = find.descendant(
      of: find.byType(WorkDetailPage),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );
    await tester.scrollUntilVisible(
      find.text('Lazy track 1999', findRichText: true),
      600,
      scrollable: detailScrollable,
      maxScrolls: 400,
    );
    expect(find.text('Lazy track 1999', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search stops filtering after leaving while the tree loads', (
    tester,
  ) async {
    final pending = Completer<LibraryTreeSnapshot>();
    final fixture = AppRuntimeWidgetTestFixture(
      libraryTreeSnapshotBuilder: (_) => pending.future,
    );
    addTearDown(fixture.dispose);
    final track = testMusicTrack(
      name: 'Search track',
      path: '/library/track.mp3',
      isSingle: true,
      groupKey: '/library/track.mp3',
      groupTitle: 'Search track',
    );
    fixture.library.addTracks([track], persist: false);
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
    // Finish category I/O first so the search waits specifically on the tree.
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump(const Duration(milliseconds: 550));
    await tester.tap(
      find.byKey(const ValueKey<String>('library_search_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.enterText(
      find.byKey(const ValueKey<String>('app_search_field')),
      'Search',
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    final node = _ReadCountingTrackNode(track);
    pending.complete(LibraryTreeSnapshot(tree: [node], leafFolderCount: 0));
    await tester.pumpAndSettle();
    expect(node.reads, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('library search reopens with an empty query at the top', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final tracks = List.generate(
      30,
      (index) => testMusicTrack(
        name: 'Search audio $index',
        path: '/library/search-$index.mp3',
        groupKey: '/library/search-$index.mp3',
        groupTitle: 'Search audio $index',
        isSingle: true,
      ),
    );
    fixture.library.addTracks(tracks, persist: false);
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
    await tester.runAsync(fixture.library.audioLibraryCategorySnapshot);
    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, fixture.library);
    Future<void> openSearch() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await pumpUntilFound(
        tester,
        find.byKey(const ValueKey<String>('app_search_field')),
      );
      await pumpAndSettleWithAsync(tester);
    }

    await openSearch();
    final field = find.byKey(const ValueKey<String>('app_search_field'));
    await tester.enterText(field, 'Search');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 250));
    await pumpAndSettleWithAsync(tester);
    final list = find.byKey(
      const ValueKey<String>('library_search_results_all'),
    );
    tester.widget<ListView>(list).controller!.jumpTo(500);
    await tester.pump();
    Navigator.of(tester.element(find.byType(LibrarySearchPage))).pop();
    await pumpAndSettleWithAsync(tester);
    await openSearch();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(list, findsNothing);
    expect(
      tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey('library_search_suggestions')),
          )
          .controller!
          .offset,
      0,
    );
    await tester.enterText(field, 'Search');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntilFound(tester, list);
    expect(tester.widget<ListView>(list).controller!.offset, 0);
    expect(tester.takeException(), isNull);
  });

  for (final count in [100, 1000, 5000]) {
    testWidgets('$count search results only build visible track rows', (
      WidgetTester tester,
    ) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const folderPath = '/library/search-large';
      final tracks = List<MusicTrack>.generate(
        count,
        (index) => testMusicTrack(
          name: 'Search track ${index.toString().padLeft(4, '0')}',
          path: '$folderPath/track-$index.mp3',
          groupKey: folderPath,
          groupTitle: 'Search folder',
        ),
        growable: false,
      );
      fixture.runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
      fixture.runtimeGraph.library.addTracks(
        tracks,
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await pumpUntilFound(
        tester,
        find.byKey(const ValueKey<String>('app_search_field')),
      );
      await pumpAndSettleWithAsync(tester);
      await tester.enterText(
        find.byKey(const ValueKey<String>('app_search_field')),
        'Search track',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 250));
      await pumpUntilFound(
        tester,
        find.text('Search track 0000', findRichText: true),
      );

      final builtRows = find.textContaining('Search track', findRichText: true);
      expect(builtRows.evaluate().length, lessThan(100));
      final lastTrack =
          'Search track ${(count - 1).toString().padLeft(4, '0')}';
      expect(find.text(lastTrack, findRichText: true), findsNothing);

      await tester.scrollUntilVisible(
        find.text(lastTrack, findRichText: true),
        600,
        scrollable: find
            .descendant(
              of: find.byKey(
                const ValueKey<String>('library_search_results_all'),
              ),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: count,
      );
      expect(find.text(lastTrack, findRichText: true), findsOneWidget);
    });
  }

  testWidgets('library search exposes retry and recovers after tree failure', (
    WidgetTester tester,
  ) async {
    var attempts = 0;
    var shouldFail = true;
    final fixture = AppRuntimeWidgetTestFixture(
      libraryCardSnapshotBuilder: (payload) async {
        attempts++;
        if (shouldFail) throw StateError('synthetic tree failure');
        return const LibraryOrganizer().buildTree(
          tracks: payload.tracks,
          watchedFolders: payload.watchedFolders,
          watchedLibraries: payload.watchedLibraries,
        );
      },
      libraryTreeSnapshotBuilder: (payload) async {
        attempts++;
        if (shouldFail) throw StateError('synthetic tree failure');
        return const LibraryOrganizer().buildTree(
          tracks: payload.tracks,
          watchedFolders: payload.watchedFolders,
          watchedLibraries: payload.watchedLibraries,
        );
      },
    );
    addTearDown(fixture.dispose);
    const folderPath = '/library/retry-search';
    fixture.runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
    fixture.runtimeGraph.library.addTracks(
      <MusicTrack>[
        testMusicTrack(
          name: 'Recovered track',
          path: '$folderPath/track.mp3',
          groupKey: folderPath,
          groupTitle: 'Retry folder',
        ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('library_search_button')),
    );
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey<String>('app_search_field')),
    );
    await pumpAndSettleWithAsync(tester);
    await tester.enterText(
      find.byKey(const ValueKey('app_search_field')),
      'Recovered',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey<String>('library_search_error')),
    );
    await pumpAndSettleWithAsync(tester);

    shouldFail = false;
    await tester.tap(find.text(fixture.languageProvider.tr('retry')));
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey<String>('library_search_results_all')),
    );
    await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('app_search_field')),
      'Recovered',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 250));
    await pumpUntilFound(
      tester,
      find.text('Recovered track', findRichText: true),
    );

    expect(attempts, greaterThanOrEqualTo(2));
    expect(
      find.byKey(const ValueKey<String>('library_search_error')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('library search results support multi-selection mode', (
    WidgetTester tester,
  ) async {
    const safeBottom = 20.0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 700);
    tester.view.padding = const FakeViewPadding(bottom: safeBottom);
    tester.view.viewPadding = const FakeViewPadding(bottom: safeBottom);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    const folderPath = '/library/search-selection';
    final collections = TestCollectionStore();
    addTearDown(collections.dispose);
    fixture.runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
    fixture.runtimeGraph.library.addTracks(
      <MusicTrack>[
        for (var index = 0; index < 14; index++)
          testMusicTrack(
            name: 'Selectable track $index',
            path: '$folderPath/track$index.mp3',
            groupKey: folderPath,
            groupTitle: 'Selectable search work',
          ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(
      fixture.build(
        const LibraryTab(),
        overrides: [collectionStoreProvider.overrideWithValue(collections)],
      ),
    );
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
    await tester.tap(
      find.byKey(const ValueKey<String>('library_search_button')),
    );
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey<String>('app_search_field')),
    );
    await pumpAndSettleWithAsync(tester);
    await tester.enterText(
      find.byKey(const ValueKey('app_search_field')),
      'Selectable track',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntilFound(
      tester,
      find.text('search-selection', findRichText: true),
    );
    await pumpAndSettleWithAsync(tester);

    final searchFolder = find.byKey(
      const ValueKey<String>('search_/library/search-selection'),
    );
    final searchFolderTitle = find.descendant(
      of: searchFolder,
      matching: find.text('search-selection', findRichText: true),
    );
    final firstTrack = find.byKey(
      const ValueKey('search_$folderPath/track0.mp3'),
    );
    expect(firstTrack, findsOneWidget);
    final results = find.byKey(const ValueKey('library_search_results_all'));
    final scroll = tester.widget<ScrollView>(results).controller!;
    final searchField = find.byKey(const ValueKey('app_search_field_shell'));
    final headerBottom = tester.getRect(searchField).bottom;
    expect(
      tester.getRect(searchFolder).top - headerBottom,
      AppPageHeaderMetrics.firstContentSpacing,
    );
    scroll.jumpTo(12);
    await tester.pump();
    final initialTop = tester.getTopLeft(searchFolder).dy;
    await tester.longPress(searchFolderTitle);
    await pumpAndSettleWithAsync(tester);
    expect(firstTrack, findsOneWidget);
    expect(tester.getTopLeft(searchFolder).dy, initialTop);
    expect(scroll.offset, 12 + AppPageHeaderMetrics.secondRowOffset);
    final batchHeader = find.byKey(
      const ValueKey<String>('library_search_batch_selection_header'),
    );
    expect(
      tester.getRect(batchHeader).bottom,
      headerBottom + AppPageHeaderMetrics.secondRowOffset,
    );
    final exitSelection = find.byKey(
      const ValueKey('library_search_exit_selection_button'),
    );
    expect(exitSelection.hitTestable(), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        fixture.languageProvider.tr('selected_count', {'count': '1'}),
      ),
      findsOneWidget,
    );
    final batchAddButton = find.byKey(
      const ValueKey<String>('library_search_batch_add_button'),
    );
    expect(batchAddButton, findsOneWidget);
    expect(tester.widget<IconButton>(batchAddButton).iconSize, 20);
    Finder headerAction(String label) => find.descendant(
      of: batchHeader,
      matching: find.byTooltip(fixture.languageProvider.tr(label)),
    );
    final more = find.byKey(const ValueKey('library_search_batch_more_button'));
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await pumpAndSettleWithAsync(tester);
    expect(find.text(fixture.languageProvider.tr('remove')), findsOneWidget);
    expect(find.text(fixture.languageProvider.tr('work_review_action')), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await pumpAndSettleWithAsync(tester);
    tester.view.physicalSize = const Size(640, 700);
    await pumpAndSettleWithAsync(tester);
    Future<void> choosePin(String label) async {
      final action = headerAction(label);
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
    }
    await choosePin('pin_to_top');
    await pumpAndSettleWithAsync(tester);
    expect(
      find.byKey(
        const ValueKey<String>('library_search_batch_selection_header'),
      ),
      findsNothing,
    );
    expect(
      fixture.settingsRepository.pinnedLibraryPaths,
      contains(PathMatcher.normalize(folderPath)),
    );
    expect(tester.getTopLeft(searchFolder).dy, initialTop);
    expect(scroll.offset, 12);

    await tester.longPress(searchFolderTitle);
    await pumpAndSettleWithAsync(tester);
    expect(
      find.byKey(
        const ValueKey<String>('library_search_batch_selection_header'),
      ),
      findsOneWidget,
    );
    await choosePin('unpin_from_top');
    await pumpAndSettleWithAsync(tester);
    expect(
      find.byKey(
        const ValueKey<String>('library_search_batch_selection_header'),
      ),
      findsNothing,
    );
    expect(
      fixture.settingsRepository.pinnedLibraryPaths,
      isNot(contains(PathMatcher.normalize(folderPath))),
    );
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastTrack = find.byKey(
      const ValueKey('search_$folderPath/track13.mp3'),
    );
    expect(
      tester.getRect(results).bottom - tester.getRect(lastTrack).bottom,
      closeTo(safeBottom + AppSpacing.md, 0.5),
    );

    tester.view.physicalSize = const Size(320, 1600);
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(scroll.position.maxScrollExtent, 0);
    await tester.longPress(searchFolderTitle);
    await pumpAndSettleWithAsync(tester);
    expect(scroll.offset, 0);
    expect(
      tester.getRect(searchFolder).top - tester.getRect(batchHeader).bottom,
      AppPageHeaderMetrics.firstContentSpacing,
    );
    final deselectAll = find.byKey(
      const ValueKey('library_search_batch_select_all_button'),
    );
    expect(
      tester.widget<IconButton>(deselectAll).tooltip,
      fixture.languageProvider.tr('deselect_all'),
    );
    await tester.tap(deselectAll);
    await pumpAndSettleWithAsync(tester);
    expect(batchHeader, findsNothing);
    expect(scroll.offset, 0);
    await finishLibraryTest(tester, fixture);
  });

  testWidgets('removing a library audio shows undo and retains other audios', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    const folderPath = '/library/remove-folder-audio';
    final removedTrack = testMusicTrack(
      name: 'Remove this track',
      path: '$folderPath/remove.mp3',
      groupKey: folderPath,
      groupTitle: 'Remove folder audio',
      isSingle: true,
    );
    final retainedTrack = testMusicTrack(
      name: 'Keep this track',
      path: '$folderPath/keep.mp3',
      groupKey: folderPath,
      groupTitle: 'Remove folder audio',
      isSingle: true,
    );
    runtimeGraph.library.addWatchedFolder(folderPath, notify: false);
    runtimeGraph.library.addTracks(
      <MusicTrack>[removedTrack, retainedTrack],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
    await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
    await tester.pump(const Duration(milliseconds: 350));

    final removedTrackFinder = find.text(
      'Remove this track',
      findRichText: true,
    );
    final retainedTrackFinder = find.text(
      'Keep this track',
      findRichText: true,
    );
    await pumpUntilFound(tester, removedTrackFinder);
    final trackCard = find.ancestor(
      of: removedTrackFinder,
      matching: find.byType(SwipeRevealCard),
    );
    expect(
      tester.widget<SwipeRevealCard>(trackCard.first).actionLabel,
      fixture.languageProvider.tr('remove'),
    );
    tester.widget<SwipeRevealCard>(trackCard.first).onRemove();

    var removalCompleted = false;
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        retainedTrackFinder,
        findsOneWidget,
        reason: 'The remaining track should not blank while refreshing',
      );
      if (removedTrackFinder.evaluate().isEmpty) {
        removalCompleted = true;
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(removalCompleted, isTrue);

    await pumpUntilFound(
      tester,
      find.textContaining(fixture.languageProvider.tr('audio_removed')),
    );
    expect(
      find.textContaining(fixture.languageProvider.tr('undo')),
      findsOneWidget,
    );

    await tester.tap(find.textContaining(fixture.languageProvider.tr('undo')));
    await pumpUntilFound(tester, removedTrackFinder);

    expect(find.text('Keep this track', findRichText: true), findsOneWidget);
  });

  testWidgets(
    'excluding a library audio keeps the view stable while refreshing',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/recoverable-audio';
      final removedTrack = testMusicTrack(
        name: 'Exclude this track',
        path: '$libraryPath/exclude.mp3',
        groupKey: libraryPath,
        groupTitle: 'Recoverable audio',
        isSingle: true,
      );
      final retainedTrack = testMusicTrack(
        name: 'Retain this track',
        path: '$libraryPath/retain.mp3',
        groupKey: libraryPath,
        groupTitle: 'Recoverable audio',
        isSingle: true,
      );
      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          removedTrack,
          retainedTrack,
        ], persist: false)
        ..addTracks(
          <MusicTrack>[removedTrack, retainedTrack],
          persist: false,
        );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.pump(const Duration(milliseconds: 350));

      final removedTrackFinder = find.text(
        'Exclude this track',
        findRichText: true,
      );
      final retainedTrackFinder = find.text(
        'Retain this track',
        findRichText: true,
      );
      await pumpUntilFound(tester, removedTrackFinder);
      final trackCard = find.ancestor(
        of: removedTrackFinder,
        matching: find.byType(SwipeRevealCard),
      );
      expect(
        tester.widget<SwipeRevealCard>(trackCard.first).actionLabel,
        fixture.languageProvider.tr('exclude'),
      );
      tester.widget<SwipeRevealCard>(trackCard.first).onRemove();

      var removalCompleted = false;
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          retainedTrackFinder,
          findsOneWidget,
          reason: 'Recoverable exclusion should not blank the view',
        );
        if (removedTrackFinder.evaluate().isEmpty) {
          removalCompleted = true;
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }

      expect(removalCompleted, isTrue);
      expect(
        find.textContaining(fixture.languageProvider.tr('undo')),
        findsOneWidget,
      );
      expect(
        runtimeGraph.library.excludedTracksForLibrary(libraryPath),
        isEmpty,
      );
      for (var i = 0; i < 65; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        if (runtimeGraph.library
            .excludedTracksForLibrary(libraryPath)
            .isNotEmpty) {
          break;
        }
      }
      expect(
        runtimeGraph.library.excludedTracksForLibrary(libraryPath),
        <String>[PathMatcher.normalize(removedTrack.path)],
      );
    },
  );

  testWidgets(
    'search suggestion sections retain independent expansion and selection',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.library.addTracks([
        for (var i = 0; i < 20; i++)
          testMusicTrack(
            name: 'Categorized audio $i',
            path: '/imports/category_$i.mp3',
            groupKey: '__single_files__',
            groupTitle: 'Imported files',
            isSingle: true,
          ),
      ], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      await tester.runAsync(() async {
        for (var i = 0; i < 20; i++) {
          await fixture.library.saveAudioDetail(
            AudioDetail.empty(
              AudioDetailTarget.singleAudioFile('/imports/category_$i.mp3'),
            ).copyWith(
              tags: ['Long tag number $i'],
              voiceActors: ['Voice Actor $i'],
            ),
          );
        }
        await fixture.library.audioLibraryCategorySnapshot();
      });
      await tester.pumpWidget(fixture.build(const LibrarySearchPage()));
      await pumpAndSettleWithAsync(tester);
      final tags = find.byKey(const ValueKey('library_search_tags'));
      final voices = find.byKey(const ValueKey('library_search_voices'));
      final field = find.byKey(const ValueKey('app_search_field'));
      Finder sectionText(Finder section, String text) => find.descendant(
        of: section,
        matching:
            text == fixture.languageProvider.tr('expand') ||
                text == fixture.languageProvider.tr('collapse')
            ? find.byTooltip(text)
            : find.text(text),
      );
      final expandLabel = fixture.languageProvider.tr('expand');
      final collapseLabel = fixture.languageProvider.tr('collapse');
      final suggestions = find.byKey(
        const ValueKey('library_search_suggestions'),
      );
      await tester.scrollUntilVisible(
        sectionText(tags, expandLabel),
        200,
        scrollable: find.descendant(
          of: suggestions,
          matching: find.byType(Scrollable),
        ),
      );
      expect(
        tester.widget<AppSearchSuggestionSection>(tags).items,
        hasLength(20),
      );
      final tagChips = find.descendant(
        of: tags,
        matching: find.byType(AppElementChipSliver),
      );
      final tagsState = tester.state(tagChips);
      await tester.tap(sectionText(tags, expandLabel));
      await pumpAndSettleWithAsync(tester);
      expect(sectionText(tags, collapseLabel), findsOneWidget);
      expect(sectionText(voices, collapseLabel), findsNothing);

      await Scrollable.ensureVisible(
        tester.element(sectionText(voices, 'Voice Actor 0')),
        alignment: 0.5,
      );
      await tester.tap(sectionText(voices, 'Voice Actor 0'));
      await pumpAndSettleWithAsync(tester);
      expect(tester.widget<TextField>(field).controller!.text, 'Voice Actor 0');
      expect(tester.state(tagChips), same(tagsState));
      expect(sectionText(tags, collapseLabel), findsOneWidget);
      expect(find.byType(LibrarySearchAllResults), findsNothing);

      await tester.enterText(field, 'Categorized');
      await pumpAndSettleWithAsync(tester);
      expect(tester.state(tagChips), same(tagsState));
      expect(sectionText(tags, collapseLabel), findsOneWidget);
      expect(sectionText(voices, expandLabel), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(sectionText(voices, expandLabel)),
        alignment: 0.5,
      );
      await tester.tap(sectionText(voices, expandLabel));
      await pumpAndSettleWithAsync(tester);
      expect(sectionText(voices, collapseLabel), findsOneWidget);
      expect(sectionText(tags, collapseLabel), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(sectionText(tags, collapseLabel)),
        alignment: 0.5,
      );
      await tester.tap(sectionText(tags, collapseLabel));
      await pumpAndSettleWithAsync(tester);
      expect(sectionText(tags, expandLabel), findsOneWidget);
      expect(sectionText(voices, collapseLabel), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets('category removal uses recoverable library audio semantics', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    const libraryPath = '/library/category-removal';
    const trackPath = '$libraryPath/tagged.mp3';
    final taggedTrack = testMusicTrack(
      name: 'Tagged library audio',
      path: trackPath,
      groupKey: libraryPath,
      groupTitle: 'Tagged library audio',
      isSingle: true,
    );
    runtimeGraph.library
      ..addWatchedLibrary(libraryPath, notify: false)
      ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
        taggedTrack,
      ], persist: false)
      ..addTracks(<MusicTrack>[taggedTrack], persist: false);
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
    await tester.runAsync(
      () => runtimeGraph.library.saveAudioDetail(
        AudioDetail.empty(
          AudioDetailTarget.singleAudioFile(trackPath),
        ).copyWith(tags: const <String>['removable']),
      ),
    );

    await tester.pumpWidget(fixture.build(const LibraryTab()));
    await tester.pump();
    await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
    await tester.tap(
      find.byKey(const ValueKey<String>('library_search_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(
      find.byKey(const ValueKey('app_search_field')),
      'removable',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    final entryCard =
      find.byKey(
        const ValueKey<String>(
          'search_$trackPath'));
    await pumpUntilFound(tester, entryCard);
    await tester.ensureVisible(entryCard);
    await pumpAndSettleWithAsync(tester);
    final swipeCard = find.descendant(
      of: entryCard,
      matching: find.byType(SwipeRevealCard),
    );
    tester.widget<SwipeRevealCard>(swipeCard).onRemove();

    await pumpUntilFound(
      tester,
      find.textContaining(fixture.languageProvider.tr('undo')),
    );
    expect(runtimeGraph.library.excludedTracksForLibrary(libraryPath), isEmpty);
    await pumpUntilNotFound(
      tester,
      find.text('Tagged library audio', findRichText: true),
    );
    for (var i = 0; i < 55; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (runtimeGraph.library
          .excludedTracksForLibrary(libraryPath)
          .isNotEmpty) {
        break;
      }
    }
    expect(runtimeGraph.library.excludedTracksForLibrary(libraryPath), <String>[
      PathMatcher.normalize(trackPath),
    ]);
  });

  testWidgets(
    'library keeps its skeleton and postpones sorting until restoration finishes',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.library.addTracks(
        [
          testMusicTrack(
            name: 'Restored library track',
            path: '/restored-library.mp3',
            groupKey: '/restored-library.mp3',
            groupTitle: '',
            isSingle: true,
          ),
        ],
        persist: false,
      );
      var sorts = 0;
      await tester.pumpWidget(
        fixture.build(
          const LibraryTab(),
          overrides: [
            librarySortedTreeUiProvider.overrideWith((ref) {
              sorts++;
              return fixture.library.libraryCards;
            }),
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(LibraryLoadingSkeleton), findsOneWidget);
      expect(find.byType(LibraryTreeList), findsNothing);
      expect(sorts, 0);

      await tester.runAsync(fixture.library.ensureCardSnapshot);
      fixture.library.syncPresentationState(isInitialized: true);
      await pumpUntilFound(tester, find.byType(LibraryTreeList));
      await pumpUntilFound(tester, find.text('Restored library track'));
      await pumpAndSettleWithAsync(tester);
      expect(sorts, 1);
      expect(find.byType(LibraryLoadingSkeleton), findsNothing);
      expect(find.text('Restored library track'), findsWidgets);
      await finishLibraryTest(tester, fixture);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'library search confirms queries and clears back to suggestions',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      final libraryService = fixture.libraryService;
      final languageProvider = fixture.languageProvider;

      runtimeGraph.library.addTracks([
        testMusicTrack(
          name: 'Soft Rain',
          path: '/library/rain/soft_rain.mp3',
          groupKey: '/library/rain/soft_rain.mp3',
          groupTitle: 'Soft Rain',
          isSingle: true,
        ),
        testMusicTrack(
          name: 'Ocean Waves',
          path: '/library/rain/ocean_waves.mp3',
          groupKey: '/library/rain/ocean_waves.mp3',
          groupTitle: 'Ocean Waves',
          isSingle: true,
        ),
        testMusicTrack(
          name: 'Folder Track One',
          path: '/library/folder/one.mp3',
          groupKey: '/library/folder',
          groupTitle: 'Folder Work',
        ),
        testMusicTrack(
          name: 'Folder Track Two',
          path: '/library/folder/two.mp3',
          groupKey: '/library/folder',
          groupTitle: 'Folder Work',
        ),
      ], persist: false);
      libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(
        buildAppRuntimeTestApp(
          runtimeGraph: runtimeGraph,
          languageProvider: languageProvider,
          child: const LibraryTab(),
        ),
      );
      await tester.pump();
      expect(
        runtimeGraph.library.snapshotCacheService.treeSnapshotRevision,
        -1,
      );
      expect(find.byType(TextField), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('library_search_button')),
        findsOneWidget,
      );

      final scanGeneration = runtimeGraph.library.tryBeginScan(source: 'Music');
      runtimeGraph.library.setScanProgress(
        generation: scanGeneration,
        stage: FolderScanStage.enumerating,
        processed: 120,
        total: 500,
        foundCount: 120,
      );
      await tester.pump(const Duration(milliseconds: 180));
      expect(
        find.byKey(const ValueKey('library_scan_progress_feedback')),
        findsOneWidget,
      );
      await tester.pump();
      expect(find.byType(AppFeedbackSurface), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(
        find.textContaining(
          languageProvider.tr('scan_processed_total', {
            'processed': 120,
            'total': 500,
          }),
        ),
        findsOneWidget,
      );
      runtimeGraph.library.finishScan(scanGeneration);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 200));
      final searchField = find.byKey(
        const ValueKey<String>('app_search_field'),
      );
      expect(searchField, findsOneWidget);
      final searchControls = find.byKey(
        const ValueKey<String>('app_search_controls_overlay'),
      );
      expect(
        find.descendant(
          of: searchControls,
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(
        find.byKey(const ValueKey('library_search_suggestions')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library_search_results_all')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('app_search_body_layer')),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      await tester.enterText(searchField, 'ocean');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 250));
      await pumpUntilFound(
        tester,
        find.text('Ocean Waves', findRichText: true),
      );
      expect(
        tester
            .widget<HeroMode>(
              find.byKey(const ValueKey('library_search_hero_mode')),
            )
            .enabled,
        isFalse,
      );
      expect(
        tester
            .widget<ListView>(
              find.byKey(const ValueKey('library_search_results_all')),
            )
            .physics,
        isA<ClampingScrollPhysics>(),
      );
      await tester.pump(const Duration(milliseconds: 350));
      await pumpUntilNotFound(
        tester,
        find.text('Soft Rain', findRichText: true),
      );

      expect(find.text('Soft Rain', findRichText: true), findsNothing);
      expect(find.text('Ocean Waves', findRichText: true), findsOneWidget);
      expect(
        runtimeGraph.library.snapshotCacheService.treeSnapshotRevision,
        libraryService.structureRevision,
      );

      await tester.tap(find.byKey(const ValueKey<String>('app_search_close')));
      await tester.pump();
      await pumpUntilFound(
        tester,
        find.byKey(const ValueKey('library_search_suggestions')),
      );
      await pumpUntilNotFound(
        tester,
        find.byKey(const ValueKey('library_search_results_all')),
      );
      expect(
        find.byKey(const ValueKey('library_search_results_all')),

        findsNothing,
      );

      expect(find.text('Ocean Waves', findRichText: true), findsNothing);
      expect(find.text('Soft Rain', findRichText: true), findsNothing);
      expect(tester.widget<TextField>(searchField).controller!.text, isEmpty);

      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets('expanding a library folder keeps its resolved cover visible', (
    WidgetTester tester,
  ) async {
    Future<String?> coverFuture = SynchronousFuture<String?>('cover-path');

    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: StatefulBuilder(
            builder: (context, setState) => ExpansionTile(
              onExpansionChanged: (expanded) {
                if (!expanded) return;
                setState(() {
                  coverFuture = SynchronousFuture<String?>(null);
                });
              },
              title: SizedBox(
                width: 80,
                height: 64,
                child: AsyncCoverImage(
                  requestKey: 'library-folder',
                  initialPath: 'cover-path',
                  future: coverFuture,
                  retryFutureBuilder: () => SynchronousFuture<String?>(null),
                  imageBuilder: (_, _) => const ColoredBox(
                    key: ValueKey('resolved-cover'),
                    color: Colors.blue,
                  ),
                  fallbackBuilder: (_) =>
                      const SizedBox(key: ValueKey('cover-fallback')),
                ),
              ),
              children: const [SizedBox(height: 40)],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('resolved-cover')), findsOneWidget);

    await tester.tap(find.byType(ExpansionTile));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byKey(const ValueKey('resolved-cover')), findsOneWidget);
    expect(find.byKey(const ValueKey('cover-fallback')), findsNothing);
  });

  testWidgets(
    'library tab shows localized empty state when search has no matches',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      final libraryService = fixture.libraryService;
      final languageProvider = fixture.languageProvider;

      runtimeGraph.library.addTracks(
        [
          testMusicTrack(
            name: 'Soft Rain',
            path: '/library/rain/soft_rain.mp3',
            groupKey: '/library/rain',
            groupTitle: 'Rain Pack',
          ),
        ],
        persist: false,
      );
      libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(
        buildAppRuntimeTestApp(
          runtimeGraph: runtimeGraph,
          languageProvider: languageProvider,
          child: const LibraryTab(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        runtimeGraph.library.snapshotCacheService.treeSnapshotRevision,
        -1,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(
        find.byKey(const ValueKey<String>('app_search_field')),
        'forest',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 260));
      await pumpUntilFound(
        tester,
        find.text(languageProvider.tr('no_search_results')),
      );

      expect(
        find.text(languageProvider.tr('no_search_results')),
        findsOneWidget,
      );
      expect(
        runtimeGraph.library.snapshotCacheService.treeSnapshotRevision,
        libraryService.structureRevision,
      );
    },
  );

  testWidgets('library edit button opens imported library management', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final libraryService = fixture.libraryService;
    final settingsRepository = fixture.settings;
    final languageProvider = fixture.languageProvider;

    const libraryRoot = '/library/root';
    const childFolder = '/library/root/child';
    const standaloneFolder = '/library/standalone';
    runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
    runtimeGraph.library.addWatchedFolder(childFolder, notify: false);
    runtimeGraph.library.addWatchedFolder(standaloneFolder, notify: false);
    runtimeGraph.library.recordLibraryEntriesForTracks(
      standaloneFolder,
      const <MusicTrack>[],
      persist: false,
    );
    libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(
      buildAppRuntimeTestApp(
        runtimeGraph: runtimeGraph,
        languageProvider: languageProvider,
        child: const LibraryTab(),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byTooltip(languageProvider.tr('add')), findsOneWidget);
    expect(find.byTooltip(languageProvider.tr('sort_by')), findsOneWidget);
    await tester.tap(find.byTooltip(languageProvider.tr('sort_by')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(languageProvider.tr('sort_by_title')), findsOneWidget);
    expect(
      tester
          .widgetList<RadioListTile<LibrarySortCriterion>>(
            find.byType(RadioListTile<LibrarySortCriterion>),
          )
          .map((tile) => tile.value),
      unorderedEquals(LibrarySortCriterion.values),
    );
    expect(
      find.text(languageProvider.tr('sort_group_by_library')),
      findsOneWidget,
    );
    final sortControls =
        tester.widget(
              find.byWidgetPredicate((widget) => widget is SegmentedButton),
            )
            as dynamic;
    expect(sortControls.segments, hasLength(3));
    expect(sortControls.multiSelectionEnabled, isTrue);
    expect(find.text(languageProvider.tr('cancel')), findsOneWidget);
    expect(find.text(languageProvider.tr('confirm')), findsOneWidget);
    final viewportSize =
        tester.view.physicalSize / tester.view.devicePixelRatio;
    final cancelRect = tester.getRect(
      find.byKey(const ValueKey('sort_options_cancel')),
    );
    final confirmButton = find.byKey(const ValueKey('sort_options_confirm'));
    final confirmRect = tester.getRect(confirmButton);
    expect(
      find.descendant(of: confirmButton, matching: find.byType(FilledButton)),
      findsOneWidget,
    );
    expect(confirmRect.bottom, lessThanOrEqualTo(viewportSize.height));
    expect(cancelRect.center.dx, greaterThan(viewportSize.width / 2));
    expect(confirmRect.left - cancelRect.right, closeTo(8, 0.01));
    expect(confirmRect.center.dy, closeTo(cancelRect.center.dy, 0.01));
    expect(confirmRect.width, lessThan(120));
    await tester.ensureVisible(
      find.text(languageProvider.tr('sort_descending')),
    );
    await tester.pump();
    await tester.tap(find.text(languageProvider.tr('sort_descending')));
    await tester.pump();
    await tester.ensureVisible(
      find.text(languageProvider.tr('sort_group_by_library')),
    );
    await tester.pump();
    await tester.tap(find.text(languageProvider.tr('sort_group_by_library')));
    await tester.pump();
    final voiceActorOption = find.text(languageProvider.tr('sort_voice_actor'));
    await tester.ensureVisible(voiceActorOption);
    await tester.pump();
    await tester.tap(voiceActorOption);
    await tester.pump();
    expect(settingsRepository.librarySortAscending, isTrue);
    expect(settingsRepository.libraryGroupByLibrary, isFalse);
    expect(settingsRepository.librarySortCriterion, LibrarySortCriterion.name);
    await tester.tap(find.text(languageProvider.tr('cancel')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byTooltip(languageProvider.tr('sort_by')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester
          .widget<RadioGroup<LibrarySortCriterion>>(
            find.byType(RadioGroup<LibrarySortCriterion>),
          )
          .groupValue,
      LibrarySortCriterion.name,
    );
    expect(_selectedSortControls(tester), <String>{'ascending'});
    await tester.tap(voiceActorOption);
    await tester.ensureVisible(
      find.text(languageProvider.tr('sort_descending')),
    );
    await tester.pump();
    await tester.tap(find.text(languageProvider.tr('sort_descending')));
    await tester.pump();
    await tester.tap(find.text(languageProvider.tr('sort_group_by_library')));
    await tester.pump();
    await tester.tap(find.text(languageProvider.tr('confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(settingsRepository.librarySortAscending, isFalse);
    expect(settingsRepository.libraryGroupByLibrary, isTrue);
    expect(
      settingsRepository.librarySortCriterion,
      LibrarySortCriterion.voiceActor,
    );
    expect(find.byTooltip(languageProvider.tr('edit_library')), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey<String>('library_edit_button')),
          )
          .icon,
      isA<LibraryEditIcon>(),
    );
    expect(
      find.byTooltip(languageProvider.tr('batch_metadata')),
      findsOneWidget,
    );
    expect(
      (tester
                  .widget<IconButton>(
                    find.byKey(
                      const ValueKey<String>('library_batch_metadata_button'),
                    ),
                  )
                  .icon
              as Icon)
          .icon,
      Icons.cloud_download_rounded,
    );
    await tester.tap(find.byTooltip(languageProvider.tr('batch_metadata')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final batchHeader = find.widgetWithText(
      TopPageHeader,
      languageProvider.tr('batch_metadata'),
    );
    final batchBackButton = find.descendant(
      of: batchHeader,
      matching: find.byType(AppHeaderBackButton),
    );
    final headerRect = tester.getRect(batchBackButton);
    final headerFade = find.ancestor(
      of: batchBackButton,
      matching: find.byWidgetPredicate((widget) => widget is FadeTransition),
    ).first;
    expect(
      tester.widget<FadeTransition>(headerFade).opacity.value,
      inExclusiveRange(0, 1),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(batchBackButton), headerRect);
    expect(tester.widget<FadeTransition>(headerFade).opacity.value, 1);
    await tester.tap(batchBackButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getRect(batchBackButton), headerRect);
    expect(
      tester.widget<FadeTransition>(headerFade).opacity.value,
      inExclusiveRange(0, 1),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(batchHeader, findsNothing);
    expect(find.byIcon(Icons.video_library_rounded), findsNothing);
    final addButton = find.byTooltip(languageProvider.tr('add'));
    expect(
      find.descendant(of: addButton, matching: find.byType(BoldAddIcon)),
      findsOneWidget,
    );
    expect(
      tester.getSize(
        find.descendant(of: addButton, matching: find.byType(BoldAddIcon)),
      ),
      const Size.square(20),
    );
    await tester.tap(addButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text(languageProvider.tr('import_folder')), findsOneWidget);
    expect(find.text(languageProvider.tr('import_file')), findsOneWidget);
    expect(find.text(languageProvider.tr('choose_library')), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await pumpAndSettleWithAsync(tester);

    await tester.tap(find.byTooltip(languageProvider.tr('edit_library')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('root'), findsOneWidget);
    expect(find.text('standalone'), findsNothing);
    expect(find.text('child'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
  });
  testWidgets('library edit keeps restored content folder visible', (
    WidgetTester tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final libraryService = fixture.libraryService;
    final languageProvider = fixture.languageProvider;

    const libraryRoot =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR';
    const childFolder = '$libraryRoot/document/primary%3AASMR%2FWorkA';
    const syntheticChildFolder = '$libraryRoot::WorkA';
    const nestedFolder = '$libraryRoot::WorkA/Disc1';
    const trackPath =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR/document/primary%3AASMR%2FWorkA%2FDisc1%2F01.mp3';

    runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
    runtimeGraph.library.addWatchedFolder(childFolder, notify: false);
    runtimeGraph.library.recordLibraryEntriesForTracks(
      libraryRoot,
      const <MusicTrack>[],
      folderPaths: const <String>[childFolder],
      persist: false,
    );
    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: '01',
          path: trackPath,
          groupKey: nestedFolder,
          groupTitle: 'Disc1',
        ),
      ],
      persist: false,
    );
    libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(
      buildAppRuntimeTestApp(
        runtimeGraph: runtimeGraph,
        languageProvider: languageProvider,
        child: const LibraryEditPage(libraryPath: libraryRoot),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('WorkA', findRichText: true), findsOneWidget);
    expect(
      libraryService
          .libraryEntriesForLibrary(libraryRoot)
          .where((entry) => entry.path == syntheticChildFolder),
      hasLength(1),
    );
    expect(
      find.text('1 \u9996\u97f3\u9891', findRichText: true),
      findsOneWidget,
    );

    final rootFolderTile = find.byKey(
      const ValueKey(syntheticChildFolder),
    );
    final rootFolderHeader = find
        .descendant(of: rootFolderTile, matching: find.byType(FileTreeRow))
        .first;
    final rootFolderHeaderHeight = tester.getSize(rootFolderHeader).height;
    final rootFolderCard = find.ancestor(
      of: rootFolderTile,
      matching: find.byType(Card),
    );
    expect(rootFolderCard, findsNothing);
    expect(rootFolderHeaderHeight, closeTo(64, 0.001));
    final folderIcon = find
        .descendant(of: rootFolderHeader, matching: find.byType(Icon))
        .first;
    expect(
      tester.widget<Icon>(folderIcon).color,
      AppDesignTokens.folderIconColor,
    );
    final folderSurface = tester.widget<Material>(
      find.byKey(
        const ValueKey('library-edit-folder-surface:$syntheticChildFolder'),
      ),
    );
    expect(folderSurface.borderRadius, FileTreeRow.borderRadius);
    expect(folderSurface.color, Colors.transparent);
    final rootExcludeButton = find
        .descendant(
          of: rootFolderTile,
          matching: _libraryEditAction(languageProvider.tr('exclude')),
        )
        .first;
    expect(tester.getSize(rootExcludeButton).height, greaterThanOrEqualTo(44));
    expect(
      (tester.widget<IconButton>(rootExcludeButton).icon as Icon).icon,
      Icons.block_rounded,
    );

    await tester.tap(
      _libraryEditAction(languageProvider.tr('exclude')).first,
    );
    await tester.pump();

    expect(find.text('WorkA', findRichText: true), findsOneWidget);
    expect(find.text('Disc1', findRichText: true), findsNothing);
    expect(_libraryEditAction(languageProvider.tr('restore')), findsOneWidget);
    expect(find.text(languageProvider.tr('restore')), findsNothing);
    expect(
      tester.widget<Icon>(folderIcon).color,
      Theme.of(tester.element(rootFolderHeader)).colorScheme.onSurfaceVariant,
    );
    expect(find.text(languageProvider.tr('excluded')), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            _libraryEditAction(languageProvider.tr('restore')),
          )
          .style
          ?.foregroundColor,
      isNull,
    );

    await tester.tap(find.text('WorkA', findRichText: true).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Disc1', findRichText: true), findsOneWidget);
    final childFolderTile = find.byKey(
      const ValueKey(nestedFolder),
    );
    final childFolderHeader = find
        .descendant(of: childFolderTile, matching: find.byType(FileTreeRow))
        .first;
    final childFolderHeaderHeight = tester.getSize(childFolderHeader).height;
    expect(childFolderHeaderHeight, lessThan(rootFolderHeaderHeight));
    expect(childFolderHeaderHeight, closeTo(48, 0.001));
    expect(tester.widget<FileTreeRow>(childFolderHeader).titleMaxLines, 1);
    expect(tester.widget<FileTreeRow>(childFolderHeader).subtitleMaxLines, 1);
    final disabledChildActions = tester
        .widgetList<IconButton>(
          _libraryEditAction(languageProvider.tr('excluded_by_parent')),
        )
        .where((button) => button.onPressed == null);
    expect(disabledChildActions, isNotEmpty);

    await tester.tap(
      _libraryEditAction(languageProvider.tr('restore')).first,
    );
    await _waitForLibraryProjection(
      tester,
      () => find.text('1 \u9996\u97f3\u9891', findRichText: true)
          .evaluate().isNotEmpty,
    );

    expect(find.text('WorkA', findRichText: true), findsOneWidget);
    expect(find.text('1 \u9996\u97f3\u9891', findRichText: true), findsWidgets);

    expect(find.text('Disc1', findRichText: true), findsOneWidget);
    expect(_libraryEditAction(languageProvider.tr('exclude')), findsWidgets);
    expect(find.text(languageProvider.tr('exclude')), findsNothing);
    await finishLibraryTest(tester, fixture);
  });

  testWidgets(
    'library edit defers scans and their results during page transitions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const root = '/deferred-edit';
      final track = testMusicTrack(
        name: 'Retained during transition',
        path: '$root/old.mp3',
        groupKey: root,
        groupTitle: 'Library',
      );
      fixture.runtimeGraph.library.addWatchedFolder(root, notify: false);
      fixture.runtimeGraph.library.addTracks(
        [track],
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      final scan = Completer<LibraryEntryDiskSnapshot>();
      final service = _QueuedEntryEditorService([scan.future]);
      final coordinator = UiInteractionCoordinator.instance;
      final transition = Object();
      coordinator.beginInteraction(transition);
      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(libraryPath: root, entryEditorService: service),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.responses, hasLength(1));
      final loadingRegion = find.byType(PlaceholderContentTransition);
      final skeleton = find.byKey(
        const ValueKey('library_edit_entries_skeleton'),
      );
      expect(skeleton, findsOneWidget);
      final skeletonRow = find.descendant(
        of: skeleton,
        matching: find.byWidgetPredicate(
          (widget) => widget is SizedBox && widget.child is Padding,
        ),
      ).first;
      expect(tester.getSize(skeletonRow).height, 64.0);
      final skeletonBounds = tester.getRect(skeleton);
      expect(skeletonBounds.bottom, greaterThanOrEqualTo(1000 - 24));
      expect(skeletonBounds.bottom, lessThan(1000 - 24 + 64));
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      await tester.pump();
      final resizedSkeletonBounds = tester.getRect(skeleton);
      expect(resizedSkeletonBounds.height, greaterThan(skeletonBounds.height));
      expect(resizedSkeletonBounds.bottom, greaterThanOrEqualTo(1200 - 24));
      expect(resizedSkeletonBounds.bottom, lessThan(1200 - 24 + 64));
      expect(tester.getSize(skeletonRow).height, 64.0);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final skeletonScroll = find.ancestor(
        of: skeleton,
        matching: _libraryListViews,
      );
      final skeletonPosition = tester
          .state<ScrollableState>(
            find.descendant(
              of: skeletonScroll,
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      await tester.drag(skeletonScroll, const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 300));
      expect(skeletonPosition.pixels, 0);
      expect(tester.getRect(skeleton), resizedSkeletonBounds);
      expect(tester.widget<PlaceholderContentTransition>(loadingRegion)
          .showPlaceholder, isTrue);
      coordinator.endInteraction(transition);
      await tester.pump(const Duration(milliseconds: 161));
      await tester.pump();
      expect(service.responses, isEmpty);
      coordinator.beginInteraction(transition);
      scan.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: const [],
          scannedFolderPaths: const {},
          authoritative: true,
        ),
      );
      await tester.pump();
      expect(fixture.runtimeGraph.library.trackByPath(track.path), same(track));
      coordinator.endInteraction(transition);
      await tester.pump(const Duration(milliseconds: 161));
      await tester.pump();
      expect(fixture.runtimeGraph.library.trackByPath(track.path), isNull);
      expect(tester.widget<PlaceholderContentTransition>(loadingRegion)
          .showPlaceholder, isFalse);
      final contentFade = find.descendant(
        of: loadingRegion,
        matching: find.byType(FadeTransition),
      ).last;
      final placeholderFade = find.ancestor(
        of: skeleton,
        matching: find.byType(FadeTransition),
      ).first;
      expect(tester.widget<FadeTransition>(placeholderFade).opacity.value, 1);
      expect(tester.widget<FadeTransition>(contentFade).opacity.value, 0);
      // Tree projection mounts the fade after the disk result is committed.
      await tester.pump();
      final halfFadeDuration = kPlaceholderContentTransitionDuration ~/ 2;
      await tester.pump(halfFadeDuration);
      expect(skeleton, findsOneWidget);
      expect(
        tester.widget<FadeTransition>(placeholderFade).opacity.value,
        closeTo(1 - kAppSpringCurve.transform(0.5), 0.05),
      );
      expect(
        tester.widget<FadeTransition>(contentFade).opacity.value,
        closeTo(kAppSpringCurve.transform(0.5), 0.05),
      );
      await tester.pump(
        kPlaceholderContentTransitionDuration - halfFadeDuration +
            const Duration(milliseconds: 1),
      );
      expect(skeleton, findsNothing);
      expect(tester.widget<FadeTransition>(contentFade).opacity.value, 1);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'library edit retains rows across coverage and updates live inputs',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const root = '/retained-edit';
      final service = _QueuedEntryEditorService([
        Future.value(
          LibraryEntryDiskSnapshot(
            audioFilePaths: const ['$root/First.mp3', '$root/Second.mp3'],
            scannedFolderPaths: const {},
            authoritative: true,
          ),
        ),
      ]);
      await tester.pumpWidget(
        fixture.build(const Scaffold()),
      );
      final navigator = Navigator.of(
        tester.element(find.byType(Scaffold).first),
      );
      unawaited(
        navigator.push(
          buildAppPageRoute<void>(
            context: navigator.context,
            child: LibraryEditPage(
              libraryPath: root,
              entryEditorService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      var rowBuilds = 0;
      final previousCallback = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousCallback?.call(element, builtOnce);
        if (element.widget is FileTreeRow) rowBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);
      for (var visit = 0; visit < 2; visit++) {
        unawaited(
          navigator.push(
            buildAppPageRoute<void>(
              context: navigator.context,
              child: const Scaffold(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pumpAndSettle();
        expect(rowBuilds, 0);
      }
      expect(service.responses, isEmpty);
      await tester.enterText(find.byType(TextField), 'First');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(tester.widget<FileTreeRow>(find.byType(FileTreeRow)).title, 'First');
      expect(find.text('Second', findRichText: true), findsNothing);
      expect(rowBuilds, greaterThan(0));

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpAndSettle();
      final row = find.byType(FileTreeRow);
      expect(Theme.of(tester.element(row)).brightness, Brightness.dark);
      final originalWidth = tester.getSize(row).width;
      await tester.binding.setSurfaceSize(const Size(600, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();
      expect(tester.getSize(row).width, isNot(originalWidth));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      UiInteractionCoordinator.instance.resetForTest();
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'covered library edit postpones resume scan until returning',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final snapshot = LibraryEntryDiskSnapshot(
        audioFilePaths: const [],
        scannedFolderPaths: const {},
        authoritative: true,
      );
      final service = _QueuedEntryEditorService([
        Future.value(snapshot),
        Future.value(snapshot),
      ]);
      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(
            libraryPath: '/covered-edit',
            entryEditorService: service,
          ),
        ),
      );
      await tester.pump();
      final navigator = Navigator.of(
        tester.element(find.byType(LibraryEditPage)),
      );
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('covering page')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      expect(service.responses, hasLength(1));
      navigator.pop();
      await tester.pumpAndSettle();
      expect(service.responses, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'standalone library edit retries failure and ignores exit callbacks',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const libraryRoot = '/library-edit-retry';
      final track = testMusicTrack(
        name: 'Retained track',
        path: '$libraryRoot/retained.mp3',
        groupKey: libraryRoot,
        groupTitle: 'Library',
      );
      fixture.runtimeGraph.library.addWatchedFolder(libraryRoot, notify: false);
      fixture.runtimeGraph.library.addTracks(
        [track],
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      final initial = Completer<LibraryEntryDiskSnapshot>();
      final retry = Completer<LibraryEntryDiskSnapshot>();
      final afterExit = Completer<LibraryEntryDiskSnapshot>();
      final service = _QueuedEntryEditorService([
        initial.future,
        retry.future,
        afterExit.future,
      ]);
      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(
            libraryPath: libraryRoot,
            entryEditorService: service,
          ),
        ),
      );
      initial.completeError(StateError('disk snapshot failed'));
      await tester.pump();
      final retryButton = find.text(fixture.languageProvider.tr('retry'));
      await _waitForLibraryProjection(
        tester,
        () => retryButton.evaluate().isNotEmpty,
      );
      expect(retryButton, findsOneWidget);
      expect(fixture.runtimeGraph.library.trackByPath(track.path), same(track));
      await tester.pumpAndSettle();
      await tester.tap(retryButton);
      retry.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: [track.path],
          scannedFolderPaths: const {},
          authoritative: true,
        ),
      );
      await pumpUntilNotFound(tester, retryButton);
      expect(retryButton, findsNothing);
      expect(find.text('Retained track', findRichText: true), findsOneWidget);
      expect(service.responses, hasLength(1));

      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      expect(service.responses, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      afterExit.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: const [],
          scannedFolderPaths: const {},
          authoritative: true,
        ),
      );
      await tester.pump();
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      expect(fixture.runtimeGraph.library.trackByPath(track.path), same(track));
      expect(tester.takeException(), isNull);
      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets(
    'library edit ignores stale scans and preserves tree on failure',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const libraryRoot = '/library';
      final first = Completer<LibraryEntryDiskSnapshot>();
      final second = Completer<LibraryEntryDiskSnapshot>();
      final third = Completer<LibraryEntryDiskSnapshot>();
      final fourth = Completer<LibraryEntryDiskSnapshot>();
      final service = _QueuedEntryEditorService(
        <Future<LibraryEntryDiskSnapshot>>[
          first.future,
          second.future,
          third.future,
          fourth.future,
        ],
      );
      final oldTrack = testMusicTrack(
        name: 'Old track',
        path: '$libraryRoot/old.mp3',
        groupKey: libraryRoot,
        groupTitle: 'Library',
      );
      fixture.runtimeGraph.library.addWatchedFolder(libraryRoot, notify: false);
      fixture.runtimeGraph.library.addTracks(
        <MusicTrack>[oldTrack],
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(
            libraryPath: libraryRoot,
            entryEditorService: service,
          ),
        ),
      );
      first.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: <String>[oldTrack.path],
          scannedFolderPaths: const <String>{},
          authoritative: true,
        ),
      );
      await _waitForLibraryProjection(
        tester,
        () => find.text('Old track', findRichText: true).evaluate().isNotEmpty,
      );
      expect(find.text('Old track', findRichText: true), findsOneWidget);
      await pumpUntilUiIdle(tester);

      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      third.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: const <String>['/library/new.mp3'],
          scannedFolderPaths: const <String>{},
          authoritative: true,
        ),
      );
      await tester.pump();
      second.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: <String>[oldTrack.path],
          scannedFolderPaths: const <String>{},
          authoritative: true,
        ),
      );
      await pumpUntilFound(tester, find.text('new', findRichText: true));
      expect(find.text('new', findRichText: true), findsOneWidget);

      final retainedTrack = testMusicTrack(
        name: 'new',
        path: '$libraryRoot/new.mp3',
        groupKey: libraryRoot,
        groupTitle: 'Library',
      );
      fixture.runtimeGraph.library.addTracks([retainedTrack], persist: false);
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      fourth.complete(
        LibraryEntryDiskSnapshot(
          audioFilePaths: const <String>[],
          scannedFolderPaths: const <String>{},
          authoritative: false,
        ),
      );
      await tester.pump();
      expect(find.text('new', findRichText: true), findsOneWidget);
      expect(
        fixture.runtimeGraph.library.trackByPath(retainedTrack.path),
        same(retainedTrack),
      );
      expect(
        fixture.runtimeGraph.library.libraryEntriesForLibrary(libraryRoot)
            .map((entry) => entry.path),
        contains(retainedTrack.path),
      );
      expect(
        find.text(fixture.languageProvider.tr('scan_failed_next_step')),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets('library edit keeps excluded tracks compact on a narrow screen', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final runtimeGraph = fixture.runtimeGraph;
    final libraryService = fixture.libraryService;
    final languageProvider = fixture.languageProvider;

    const libraryRoot =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR';
    const firstTrackPath =
        'content://com.android.externalstorage.documents/tree/primary%3AASMR/document/primary%3AASMR%2F%E3%82%8C%E3%81%84%E3%81%8D%E3%82%89%E8%80%B3%E8%88%90%E3%82%81.mp3';
    const secondTrackPath = '$libraryRoot::second-track.mp3';
    const firstTitle = '#羊娘めめ 20260326 nico 【限定ASMR｜睡眠導入】';
    const secondTitle = '陽向葵ゆか_2026_05_09_【全編無料_両耳舐めコラボ】';

    runtimeGraph.library.addWatchedLibrary(libraryRoot, notify: false);
    runtimeGraph.library.addTracks(
      [
        testMusicTrack(
          name: firstTitle,
          path: firstTrackPath,
          groupKey: libraryRoot,
          groupTitle: 'ASMR',
        ),
        testMusicTrack(
          name: secondTitle,
          path: secondTrackPath,
          groupKey: libraryRoot,
          groupTitle: 'ASMR',
        ),
      ],
      persist: false,
    );
    libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(
      buildAppRuntimeTestApp(
        runtimeGraph: runtimeGraph,
        languageProvider: languageProvider,
        child: const LibraryEditPage(libraryPath: libraryRoot),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await pumpUntilFound(
      tester,
      _libraryEditAction(languageProvider.tr('exclude'))
          .first
          .hitTestable(),
    );
    await tester.pumpAndSettle();

    final surfacePaths = <String>[firstTrackPath, secondTrackPath];
    final initialSurfaceHeights = <String, double>{
      for (final path in surfacePaths)
        path: tester
            .getSize(find.byKey(ValueKey('library-edit-track-surface:$path')))
            .height,
    };
    for (final path in surfacePaths) {
      final surface = find.byKey(ValueKey('library-edit-track-surface:$path'));
      final icon = find
          .descendant(of: surface, matching: find.byType(Icon))
          .first;
      expect(
        tester.widget<Icon>(icon).color,
        Theme.of(tester.element(surface)).colorScheme.primary,
      );
    }

    await tester.tap(
      _libraryEditAction(languageProvider.tr('exclude')).first,
    );
    await tester.pumpAndSettle();

    await tester.tap(
      _libraryEditAction(languageProvider.tr('exclude')).first,
    );
    await tester.pumpAndSettle();

    expect(find.text(firstTitle), findsOneWidget);
    expect(find.text(secondTitle), findsOneWidget);
    expect(find.textContaining('primary%3A'), findsNothing);
    expect(_libraryEditAction(languageProvider.tr('restore')), findsNWidgets(2));
    expect(find.text(languageProvider.tr('restore')), findsNothing);
    expect(find.text(languageProvider.tr('excluded')), findsNothing);
    expect(tester.takeException(), isNull);

    final tileRects = <Rect>[];
    for (final title in <String>[firstTitle, secondTitle]) {
      final tileFinder = find.ancestor(
        of: find.text(title),
        matching: find.byType(FileTreeRow),
      );
      final restoreFinder = find.descendant(
        of: tileFinder,
        matching: _libraryEditAction(languageProvider.tr('restore')),
      );
      expect(tileFinder, findsOneWidget);
      expect(restoreFinder, findsOneWidget);
      expect(tester.widget<FileTreeRow>(tileFinder).titleMaxLines, 2);
      expect(tester.widget<FileTreeRow>(tileFinder).subtitle, isNull);
      expect(tester.getSize(tileFinder).height, 48);
      final audioIcon = find
          .descendant(of: tileFinder, matching: find.byType(Icon))
          .first;
      expect(
        tester.widget<Icon>(audioIcon).color,
        Theme.of(tester.element(tileFinder)).colorScheme.onSurfaceVariant,
      );
      final restoreButton = tester.widget<IconButton>(restoreFinder);
      expect(restoreButton.style?.foregroundColor, isNull);
      expect(tester.getSize(restoreFinder).height, greaterThanOrEqualTo(44));
      expect((restoreButton.icon as Icon).icon, Icons.restore_rounded);

      final path = title == firstTitle ? firstTrackPath : secondTrackPath;
      final surfaceFinder = find.byKey(
        ValueKey('library-edit-track-surface:$path'),
      );
      expect(surfaceFinder, findsOneWidget);

      final tileRect = tester.getRect(surfaceFinder);
      final titleRect = tester.getRect(find.text(title));
      final restoreRect = tester.getRect(restoreFinder);
      final labels = find
          .ancestor(of: find.text(title), matching: find.byType(Column))
          .first;
      expect(restoreRect.left - tester.getRect(labels).right, closeTo(4, 0.01));
      expect(tileRect.height, initialSurfaceHeights[path]);
      expect(titleRect.right, lessThanOrEqualTo(restoreRect.left));
      expect(restoreRect.right, lessThanOrEqualTo(tileRect.right));
      expect(restoreRect.bottom, lessThanOrEqualTo(tileRect.bottom));
      tileRects.add(tileRect);
    }
    tileRects.sort((first, second) => first.top.compareTo(second.top));
    expect(tileRects.first.bottom, lessThanOrEqualTo(tileRects.last.top));
    expect(tester.takeException(), isNull);
    await finishLibraryTest(tester, fixture);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets(
      'library edit animates deep folders and preserves actions with large text ($reduceMotion)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        const libraryRoot = '/library';
        const folderPath = '$libraryRoot/work';
        const trackPath = '$folderPath/long.mp3';
        const title =
            'A long audio title that needs two lines at large text size';
        fixture.library.addWatchedLibrary(libraryRoot, notify: false);
        fixture.library.addTracks(
          [
            testMusicTrack(
              name: title,
              path: trackPath,
              groupKey: folderPath,
              groupTitle: 'work',
            ),
          ],
          persist: false,
        );
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
        );
        final folder = LibraryEditFolderTreeNode(
          folderPath: folderPath,
          depth: 20,
          children: [LibraryEditTrackTreeNode(trackPath)],
        );
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2),
                  disableAnimations: reduceMotion,
                ),
                child: LibraryEditTreeList(
                  libraryPath: libraryRoot,
                  nodes: [
                    folder,
                    for (var i = 0; i < 30; i++)
                      LibraryEditTrackTreeNode('$libraryRoot/extra$i.mp3'),
                  ],
                  initiallyExpanded: false,
                  onRememberFolder: (_, _) {},
                ),
              ),
            ),
          ),
        );
        final folderSurface = find.byKey(
          const ValueKey('library-edit-folder-surface:$folderPath'),
        );
        final folderRow = find.ancestor(
          of: folderSurface,
          matching: find.byType(FileTreeRow),
        );
        final collapsedHeight = tester.getSize(folderRow).height;
        expect(collapsedHeight, greaterThanOrEqualTo(48));
        expect(find.text(title), findsNothing);
        await tester.tap(find.text('work'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        final reveal = find.byKey(const ValueKey(trackPath));
        final partialHeight = tester.getSize(reveal).height;
        await tester.pump(const Duration(milliseconds: 250));
        final expandedHeight = tester.getSize(reveal).height;
        if (reduceMotion) {
          expect(partialHeight, expandedHeight);
        } else {
          expect(partialHeight, greaterThan(0));
          expect(partialHeight, lessThan(expandedHeight));
        }
        final row = find.ancestor(
          of: find.text(title),
          matching: find.byType(FileTreeRow),
        );
        final textRect = tester.getRect(find.text(title));
        final trackSurface = find.byKey(
          const ValueKey('library-edit-track-surface:$trackPath'),
        );
        final surfaceRect = tester.getRect(trackSurface);
        expect(tester.widget<Text>(find.text(title)).maxLines, 2);
        expect(tester.getSize(row).height, greaterThan(48));
        expect(tester.getSize(row).height, lessThan(collapsedHeight));
        expect(tester.getRect(row).top, tester.getRect(folderRow).bottom);
        expect(surfaceRect.width, 240);
        expect(textRect.width, greaterThan(20));
        expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
        final parentButton = find.descendant(
          of: folderSurface,
          matching: find.byType(IconButton),
        );
        await tester.tap(parentButton);
        await tester.pump();
        expect(find.text(title), findsOneWidget);
        final trackButton = find.descendant(
          of: trackSurface,
          matching: find.byType(IconButton),
        );
        expect(tester.widget<IconButton>(trackButton).onPressed, isNull);
        await tester.tap(parentButton);
        await tester.pump();
        expect(tester.widget<IconButton>(trackButton).onPressed, isNotNull);
        await tester.pumpAndSettle();
        await tester.tap(find.text('work'));
        await tester.pump();
        if (!reduceMotion) {
          await tester.pump(const Duration(milliseconds: 215));
          expect(tester.getSize(reveal).height, inExclusiveRange(0, 1));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(find.text(title), findsNothing);
        expect(tester.getSize(folderRow).height, collapsedHeight);
        await tester.tap(find.text('work'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        await tester.tap(find.text('work'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        await tester.tap(find.text('work'));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        await tester.drag(_libraryListViews, const Offset(0, -700));
        await tester.pumpAndSettle();
        expect(find.text('work'), findsNothing);
        await tester.drag(_libraryListViews, const Offset(0, 700));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  for (final initiallyExpanded in [false, true]) {
    testWidgets(
      'library edit builds large folder children lazily ($initiallyExpanded)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(800, 600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final folder = LibraryEditFolderTreeNode(
          folderPath: '/large-edit/work',
          depth: 0,
          children: List.generate(
            2000,
            (i) => LibraryEditTrackTreeNode('/large-edit/work/$i.mp3'),
          ),
        );
        await tester.pumpWidget(
          fixture.build(
            LibraryEditTreeList(
              libraryPath: '/large-edit',
              nodes: [folder],
              initiallyExpanded: initiallyExpanded,
              onRememberFolder: (_, _) {},
            ),
          ),
        );
        if (!initiallyExpanded) {
          expect(find.byType(FileTreeRow), findsOneWidget);
          await tester.tap(find.text('work'));
          expect(tester.binding.transientCallbackCount, lessThan(10));
          await tester.pump();
          expect(find.byType(FileTreeRow).evaluate().length, lessThan(100));
          await tester.pumpAndSettle();
        }
        expect(find.byType(FileTreeRow).evaluate().length, lessThan(40));
        await tester.drag(_libraryListViews, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.byType(FileTreeRow).evaluate().length, lessThan(40));
        await tester.drag(_libraryListViews, const Offset(0, 600));
        await tester.pumpAndSettle();
        await tester.tap(find.text('work'));
        await tester.pumpAndSettle();
        expect(find.byType(FileTreeRow), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'library edit builds large root file lists lazily',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      const root = '/large-edit';
      final tracks = List.generate(
        2000,
        (index) => testMusicTrack(
          name: 'Audio $index',
          path: '$root/$index.mp3',
          groupKey: root,
          groupTitle: 'Library',
        ),
      );
      fixture.runtimeGraph.library.addWatchedLibrary(root, notify: false);
      fixture.runtimeGraph.library.addTracks(
        tracks,
        persist: false,
      );
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      final service = _QueuedEntryEditorService([
        Future.value(
          LibraryEntryDiskSnapshot(
            audioFilePaths: tracks.map((track) => track.path).toList(),
            scannedFolderPaths: const {},
            authoritative: true,
          ),
        ),
      ]);
      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(libraryPath: root, entryEditorService: service),
        ),
      );
      await _waitForLibraryProjection(
        tester,
        () => find.byType(FileTreeRow).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(FileTreeRow).evaluate().length, lessThan(40));
      await tester.drag(_libraryListViews.last, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.byType(FileTreeRow).evaluate().length, lessThan(40));
      expect(tester.takeException(), isNull);
      await finishLibraryTest(tester, fixture);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'library edit page renders search bar in header second row capsule and filters tree',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      final libraryService = fixture.libraryService;
      final languageProvider = fixture.languageProvider;

      const libraryRoot = '/library';
      final firstTrack = testMusicTrack(
        name: 'First Song',
        path: '$libraryRoot/first.mp3',
        groupKey: libraryRoot,
        groupTitle: 'Library',
      );
      final secondTrack = testMusicTrack(
        name: 'Second Track',
        path: '$libraryRoot/second.mp3',
        groupKey: libraryRoot,
        groupTitle: 'Library',
      );

      runtimeGraph.library.addWatchedFolder(libraryRoot, notify: false);
      runtimeGraph.library.addTracks(
        <MusicTrack>[firstTrack, secondTrack],
        persist: false,
      );
      libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      final service = _QueuedEntryEditorService([
        Future.value(
          LibraryEntryDiskSnapshot(
            audioFilePaths: <String>[firstTrack.path, secondTrack.path],
            scannedFolderPaths: const <String>{},
            authoritative: true,
          ),
        ),
      ]);

      await tester.pumpWidget(
        fixture.build(
          LibraryEditPage(
            libraryPath: libraryRoot,
            entryEditorService: service,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('First Song', findRichText: true), findsOneWidget);
      expect(find.text('Second Track', findRichText: true), findsOneWidget);

      final searchField = find.byType(TextField);
      expect(searchField, findsOneWidget);

      // Verify search field is inside a HeaderFloatingSurface within TopPageHeader
      final headerFinder = find.byType(TopPageHeader);
      expect(headerFinder, findsOneWidget);
      final searchInHeader = find.descendant(
        of: headerFinder,
        matching: find.byType(TextField),
      );
      expect(searchInHeader, findsOneWidget);

      // Filter by "First"
      await tester.enterText(searchField, 'First');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _waitForLibraryProjection(
        tester,
        () => find.text('Second Track', findRichText: true).evaluate().isEmpty,
      );

      expect(find.text('First Song', findRichText: true), findsOneWidget);
      expect(find.text('Second Track', findRichText: true), findsNothing);

      final firstSong = tester.widget<RichText>(
        find.text('First Song', findRichText: true),
      );
      expect(
        (firstSong.text as TextSpan).children!.first.style!.fontWeight,
        FontWeight.w900,
      );

      // Filter by non-matching text
      await tester.enterText(searchField, 'Nonexistent');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _waitForLibraryProjection(
        tester,
        () => find.text(languageProvider.tr('no_search_results'))
            .evaluate().isNotEmpty,
      );

      expect(find.text('First Song', findRichText: true), findsNothing);
      expect(find.text('Second Track', findRichText: true), findsNothing);
      expect(
        find.text(languageProvider.tr('no_search_results')),
        findsOneWidget,
      );

      // Clear search using clear button
      final clearButton = find.byIcon(Icons.clear_rounded);
      expect(clearButton, findsOneWidget);
      await tester.tap(clearButton);
      await _waitForLibraryProjection(
        tester,
        () => find.text('Second Track', findRichText: true).evaluate().isNotEmpty,
      );

      expect(find.text('First Song', findRichText: true), findsOneWidget);
      expect(find.text('Second Track', findRichText: true), findsOneWidget);
      expect(find.text(languageProvider.tr('no_search_results')), findsNothing);
      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets(
    'library search expands matched work folders and collapses back',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      final libraryService = fixture.libraryService;

      runtimeGraph.library.addTracks(
        [
          testMusicTrack(
            name: 'Ocean Chapter',
            path: '/library/work/ocean_chapter.mp3',
            groupKey: '/library/work',
            groupTitle: 'Rain Work',
          ),
          testMusicTrack(
            name: 'Quiet Chapter',
            path: '/library/work/quiet_chapter.mp3',
            groupKey: '/library/work',
            groupTitle: 'Rain Work',
          ),
        ],
        persist: false,
      );
      libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      await pumpUntilFound(
        tester,
        find.byKey(const ValueKey<String>('library_search_suggestions')),
      );
      expect(find.text('Ocean Chapter', findRichText: true), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey<String>('app_search_field')),
        'ocean',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 250));
      await pumpUntilFound(
        tester,
        find.text('Ocean Chapter', findRichText: true),
      );
      expect(find.text('Quiet Chapter', findRichText: true), findsNothing);

      await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey<String>('app_search_field')),
        '',
      );
      await tester.pump(const Duration(milliseconds: 250));
      await pumpUntilNotFound(
        tester,
        find.text('Ocean Chapter', findRichText: true),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    },
  );

  testWidgets(
    'library search combines suggested elements and typed terms with AND',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      final libraryService = fixture.libraryService;
      const healingPath = '/library/healing-work';
      const whisperPath = '/library/whisper-work';

      runtimeGraph.library.addTracks([
        testMusicTrack(
          name: 'Healing track',
          path: '$healingPath/track.mp3',
          groupKey: healingPath,
          groupTitle: 'Healing work',
        ),
        testMusicTrack(
          name: 'Whisper track',
          path: '$whisperPath/track.mp3',
          groupKey: whisperPath,
          groupTitle: 'Whisper work',
        ),
      ], persist: false);
      libraryService.syncSlice(isInitialized: true, detailRevision: 0);
      await tester.runAsync(() async {
        await runtimeGraph.library.saveAudioDetail(
          AudioDetail.empty(
            AudioDetailTarget.libraryRootFolder(healingPath),
          ).copyWith(tags: const <String>['healing', 'whisper']),
        );
        await runtimeGraph.library.saveAudioDetail(
          AudioDetail.empty(
            AudioDetailTarget.libraryRootFolder(whisperPath),
          ).copyWith(tags: const <String>['whisper']),
        );
      });

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('library_search_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      await pumpAndSettleWithAsync(tester);
      final field = find.byKey(const ValueKey('app_search_field'));
      final tags = find.byKey(const ValueKey('library_search_tags'));
      Future<void> toggleTag(String text) async {
        final chip = find.descendant(of: tags, matching: find.text(text));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await pumpAndSettleWithAsync(tester);
      }

      await toggleTag('healing');
      await toggleTag('whisper');
      expect(find.byType(LibrarySearchAllResults), findsNothing);
      expect(
        tester.widget<TextField>(field).controller!.text,
        contains('healing'),
      );
      expect(
        tester.widget<TextField>(field).controller!.text,
        contains('whisper'),
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntilFound(
        tester,
        find.text('healing-work', findRichText: true),
      );
      expect(find.text('whisper-work', findRichText: true), findsNothing);

      // Add a text term to the two metadata terms before confirmation.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('app_search_element_summary')),
          matching: find.byIcon(Icons.search_rounded),
        ),
      );
      await tester.pump();
      await tester.enterText(field, 'healing,whisper,work');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntilFound(
        tester,
        find.text('healing-work', findRichText: true),
      );
      expect(find.text('whisper-work', findRichText: true), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('app_search_element_summary')),
          matching: find.byIcon(Icons.search_rounded),
        ),
      );
      await tester.pump();
      await tester.enterText(field, 'healing,whisper,ocean');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await pumpUntilFound(
        tester,
        find.text(fixture.languageProvider.tr('no_search_results')),
      );
      expect(find.text('healing-work', findRichText: true), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    },
  );

  testWidgets(
    'child folder tile height in library tree is exactly 44 and uses rounded border',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/tree-height';
      final rootTrack = MusicTrack(
        path: '/library/tree-height/disc/audio.mp3',
        displayName: 'audio.mp3',
        groupKey: libraryPath,
        groupTitle: 'tree-height',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(minutes: 1),
      );
      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          rootTrack,
        ], persist: false)
        ..addTracks(<MusicTrack>[rootTrack], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      final childFolder = FolderNode(
        'disc',
        '/library/tree-height/disc',
        depth: 1,
      );
      childFolder.addChild(TrackNode(rootTrack));

      await tester.pumpWidget(
        fixture.build(
          Material(
            child: SingleChildScrollView(
              child: LibraryTreeItem(node: childFolder),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final discFolderFinder = find.text('disc', findRichText: true);
      expect(discFolderFinder, findsOneWidget);

      final childExpansionTileFinder = find.ancestor(
        of: discFolderFinder,
        matching: find.byType(ExpansionTile),
      );
      expect(childExpansionTileFinder, findsOneWidget);

      final childExpansionTile = tester.widget<ExpansionTile>(
        childExpansionTileFinder,
      );
      expect(childExpansionTile.shape, isA<RoundedRectangleBorder>());
      expect(childExpansionTile.collapsedShape, isA<RoundedRectangleBorder>());
      final shape = childExpansionTile.shape as RoundedRectangleBorder;
      expect(shape.borderRadius, isA<BorderRadius>());
      expect((shape.borderRadius as BorderRadius).topLeft.x, 8.0);

      final childListTileFinder = find.ancestor(
        of: discFolderFinder,
        matching: find.byType(ListTile),
      );
      final size = tester.getSize(childListTileFinder);
      expect(size.height, 44.0);

      expect(
        find.descendant(
          of: childExpansionTileFinder,
          matching: find.byIcon(Icons.add_circle_rounded),
        ),
        findsNothing,
      );
      final childFolderSwipeCardFinder = find.ancestor(
        of: discFolderFinder,
        matching: find.byType(SwipeRevealCard),
      );
      expect(childFolderSwipeCardFinder, findsOneWidget);

      final swipeCard = tester.widget<SwipeRevealCard>(
        childFolderSwipeCardFinder,
      );
      expect(swipeCard.actionLabel, fixture.languageProvider.tr('remove'));
      expect(
        find.descendant(
          of: childFolderSwipeCardFinder,
          matching: find.byTooltip(fixture.languageProvider.tr('more_actions')),
        ),
        findsNothing,
      );
      if (defaultTargetPlatform != TargetPlatform.windows) {
        await finishLibraryTest(tester, fixture);
        return;
      }
      await tester.tap(
        discFolderFinder,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final removeButtonFinder = find.text(fixture.languageProvider.tr('remove'));
      expect(removeButtonFinder, findsOneWidget);

      await tester.tap(removeButtonFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.textContaining(fixture.languageProvider.tr('undo')),
        findsOneWidget,
      );
      expect(
        find.text(fixture.languageProvider.tr('folder_removed')),
        findsOneWidget,
      );

      await finishLibraryTest(tester, fixture);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'library root folder ignores horizontal drags and retains menu actions',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/RJ123456-pinned-test';
      final rootTrack = MusicTrack(
        path: '$libraryPath/audio.mp3',
        displayName: 'audio.mp3',
        groupKey: libraryPath,
        groupTitle: 'pinned-test',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(minutes: 1),
      );
      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          rootTrack,
        ], persist: false)
        ..addTracks(<MusicTrack>[rootTrack], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.pump(const Duration(milliseconds: 350));

      final rootFolderFinder = find.text(
        'RJ123456-pinned-test',
        findRichText: true,
      );
      final swipeCardFinder = find.ancestor(
        of: rootFolderFinder,
        matching: find.byType(SwipeRevealCard),
      );
      expect(swipeCardFinder, findsOneWidget);

      final swipeCard = tester.widget<SwipeRevealCard>(swipeCardFinder);
      final pin = swipeCard.buildMenu!().singleWhere((action) => action.label == fixture.languageProvider.tr('pin_to_top'));
      expect(pin.icon, Icons.push_pin_rounded);

      final initialRect = tester.getRect(rootFolderFinder);
      for (final dx in [-180.0, 180.0]) {
        await tester.drag(rootFolderFinder, Offset(dx, 0));
        await tester.pumpAndSettle();
        expect(tester.getRect(rootFolderFinder), initialRect);
        expect(
          find.byTooltip(fixture.languageProvider.tr('remove_audio_folder')),
          findsNothing,
        );
        expect(
          find.byTooltip(fixture.languageProvider.tr('pin_to_top')),
          findsNothing,
        );
      }

      // Pin badge not shown initially
      expect(
        find.byKey(
          ValueKey<String>(
            'library_pinned_${PathMatcher.normalize(libraryPath)}',
          ),
        ),
        findsNothing,
      );

      expect(
        find.descendant(
          of: swipeCardFinder,
          matching: find.byTooltip(fixture.languageProvider.tr('more_actions')),
        ),
        findsNothing,
      );
      if (defaultTargetPlatform != TargetPlatform.windows) {
        await finishLibraryTest(tester, fixture);
        return;
      }
      await tester.tap(
        rootFolderFinder,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text(fixture.languageProvider.tr('remove')), findsOneWidget);
      await tester.tap(find.text(fixture.languageProvider.tr('pin_to_top')));
      await tester.pump();
      await pumpUntilFound(
        tester,
        find.byKey(
          ValueKey<String>(
            'library_pinned_${PathMatcher.normalize(libraryPath)}',
          ),
        ),
      );

      // Pin badge is now shown on cover
      expect(
        fixture.settings.pinnedLibraryPaths,
        contains(PathMatcher.normalize(libraryPath)),
      );
      expect(
        find.byKey(
          ValueKey<String>(
            'library_pinned_${PathMatcher.normalize(libraryPath)}',
          ),
        ),
        findsOneWidget,
      );
      final codeRow = tester.widget<LibraryLikeDetailInfoLine>(
        find.ancestor(
          of: find.text('RJ123456', findRichText: true),
          matching: find.byType(LibraryLikeDetailInfoLine),
        ),
      );
      expect(codeRow.trailingText, 'RJ123456');
      final pinPosition = tester.widget<Positioned>(
        find
            .ancestor(
              of: find.byKey(
                ValueKey<String>(
                  'library_pinned_${PathMatcher.normalize(libraryPath)}',
                ),
              ),
              matching: find.byType(Positioned),
            )
            .first,
      );
      expect(pinPosition.right, -2);
      expect(pinPosition.top, -2);
      expect(pinPosition.left, isNull);

      final updatedSwipeCard = tester.widget<SwipeRevealCard>(swipeCardFinder);
      final unpin = updatedSwipeCard.buildMenu!().singleWhere((action) => action.label == fixture.languageProvider.tr('unpin_from_top'));
      expect(unpin.iconWidget, isA<PushPinOffIcon>());

      await finishLibraryTest(tester, fixture);
    },
    variant: kBothPlatforms,
  );

  for (final (displayMode, single) in [
    (WorkLibraryDisplayMode.list, false),
    (WorkLibraryDisplayMode.grid, false),
    (WorkLibraryDisplayMode.list, true),
  ]) {
    testWidgets(
      'Windows ${single ? 'single file' : 'folder work'} context menu edits in the right pane in $displayMode',
      (tester) async {
        setTestViewport(tester, const Size(1280, 800));
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
          configureSettingsRepository: (settings) {
            settings.workLibraryDisplayMode = displayMode;
            settings.startupPage = StartupPage.library;
            settings.showAsmrOne = false;
          },
        );
        addTearDown(fixture.dispose);
        fixture.settings.syncSlice(isInitialized: true);
        final directory = (await tester.runAsync(
          () => createTempTestDir('folder_work_edit_'),
        ))!;
        final root = directory.path;
        final trackPath = PathMatcher.join(root, 'track.mp3');
        final target = single
            ? AudioDetailTarget.singleAudioFile(trackPath)
            : AudioDetailTarget.libraryRootFolder(root);
        final track = testMusicTrack(
          name: 'Context edit track',
          path: trackPath,
          groupKey: root,
          groupTitle: 'Context edit work',
          isSingle: single,
        );
        if (!single) fixture.library.addWatchedFolder(root, notify: false);
        fixture.library.addTracks([track], persist: false);
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
        );
        final rootNavigatorKey = GlobalKey<NavigatorState>();
        final navigation = WorkDetailNavigation(
          rootNavigatorKey: rootNavigatorKey,
        );
        addTearDown(navigation.dispose);
        await tester.pumpWidget(
          fixture.build(
            WorkDetailNavigationScope(
              navigation: navigation,
              child: MaterialApp(
                navigatorKey: rootNavigatorKey,
                home: const MainScreen(),
              ),
            ),
          ),
        );
        await pumpUntilLibraryTreeReady(tester, fixture.library);
        final card = find.descendant(
          of: find.byType(LibraryTab),
          matching: find.byType(SwipeRevealCard),
        );
        await pumpUntilFound(tester, card);
        await tester.pump(const Duration(milliseconds: 350));

        expect(card, findsOneWidget);
        expect(
          tester
              .widget<LibraryTreeItem>(find.byType(LibraryTreeItem))
              .displayMode,
          displayMode,
        );
        await tester.tap(
          card,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        final edit = find.text(
          fixture.languageProvider.tr('audio_detail_edit_info'),
        );
        expect(edit, findsOneWidget);
        await tester.tap(edit);

        final editor = find.byType(DlsiteMetadataReviewPage);
        await pumpUntilFound(tester, editor);
        await tester.pumpAndSettle();
        expect(
          Navigator.of(tester.element(editor)),
          same(navigation.navigatorKey.currentState),
        );
        expect(rootNavigatorKey.currentState!.canPop(), isFalse);
        expect(card.hitTestable(), findsOneWidget);
        final main = find.byKey(const ValueKey('main_content_region'));
        final pane = find.byKey(const ValueKey('work_detail_pane'));
        expect(
          tester.getRect(pane).left,
          greaterThan(tester.getRect(main).right),
        );
        expect(
          tester.widget<DlsiteMetadataReviewPage>(editor).detail.target,
          fixture.library.canonicalAudioDetailTarget(target),
        );
        expect(find.byType(WorkDetailPage), findsNothing);
        final titleField = find.byKey(
          const ValueKey('metadata_edit_audio_detail_work_title'),
        );
        await tester.scrollUntilVisible(
          titleField,
          200,
          scrollable: find
              .descendant(of: editor, matching: find.byType(Scrollable))
              .first,
        );
        await tester.enterText(titleField, 'Edited work title');
        await tester.tap(find.byKey(const ValueKey('dlsite_review_confirm')));
        await pumpUntilNotFound(tester, editor);
        final saved = await tester.runAsync(
          () => fixture.library.loadAudioDetail(target),
        );
        expect(saved?.detail.workTitle, 'Edited work title');
        await tester.pumpAndSettle();
        expect(navigation.isOpen, isFalse);
        await finishLibraryTest(tester, fixture);
      },
      variant: kWindowsPlatform,
    );
  }

  testWidgets(
    'local folder download resolves Japanese ASMR and loads its directory',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/Works/RJ123456_Work';
      final rootTrack = MusicTrack(
        path: '/library/Works/RJ123456_Work/audio.mp3',
        displayName: 'audio.mp3',
        groupKey: libraryPath,
        groupTitle: 'RJ123456_Work',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(minutes: 1),
      );
      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          rootTrack,
        ], persist: false)
        ..addTracks(<MusicTrack>[rootTrack], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      final testWork = AsmrWork(
        id: 123456,
        title: 'Remote ASMR Title',
        circleName: 'Circle Name',
        sourceId: 'RJ123456',
        sourceType: 'asmr',
        sourceUrl: '',
        coverUrl: '',
        thumbnailUrl: '',
        mainCoverUrl: '',
        releaseDate: null,
        createDate: null,
        duration: Duration.zero,
        dlCount: 0,
        reviewCount: 0,
        rating: 0,
        voiceActors: const <String>[],
        tags: const <String>[],
        resources: const [
          AsmrWorkResource(
            source: AsmrCatalogSource.japaneseAsmr,
            id: 123456,
            code: 'RJ123456',
            pageUrl: '',
          ),
        ],
      );

      final japanese = _LocalDownloadJapaneseApi();
      addTearDown(japanese.close);
      final services = createTestAsmrServices(
        apiService: _LocalDownloadOneApi(),
        japaneseApiService: japanese,
      );
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      final downloads = AsmrDownloadManager(persistTasks: false);
      addTearDown(controller.dispose);
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        fixture.build(
          const LibraryTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
            asmrDownloadManagerProvider.overrideWithValue(downloads),
          ],
        ),
      );
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.pump(const Duration(milliseconds: 350));

      final rootFolderFinder = find.text('RJ123456_Work', findRichText: true);
      final swipeCardFinder = find.ancestor(
        of: rootFolderFinder,
        matching: find.byType(SwipeRevealCard),
      );
      expect(swipeCardFinder, findsOneWidget);

      final swipeCard = tester.widget<SwipeRevealCard>(swipeCardFinder);
      expect(swipeCard.buildMenu, isNotNull);
      await tester.tap(
        swipeCardFinder,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(fixture.languageProvider.tr('download')));

      final downloadPage = find.byType(AsmrDownloadPage);
      await pumpUntilFound(tester, downloadPage);
      expect(downloadPage, findsOneWidget);

      final pageWidget = tester.widget<AsmrDownloadPage>(downloadPage);
      expect(pageWidget.initialRjCode, 'RJ123456');
      expect(
        PathMatcher.normalize(pageWidget.customDestinationRoot!),
        PathMatcher.normalize('/library/Works'),
      );
      expect(pageWidget.customWorkFolderName, 'RJ123456_Work');
      expect(find.byType(FileTreeSkeleton), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('asmr_download_summary_skeleton')),
        findsOneWidget,
      );

      japanese.result.complete(testWork);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Remote ASMR Title'), findsOneWidget);
      await pumpUntilNotFound(tester, find.byType(FileTreeSkeleton));
      expect(
        find.byKey(const ValueKey('asmr_download_file_list')),
        findsOneWidget,
      );
      expect(find.text('chapter.mp3'), findsOneWidget);
      expect(
        find.text(fixture.languageProvider.tr('asmr_detail_load_failed')),
        findsNothing,
      );

      await finishLibraryTest(tester, fixture);
    },
    variant: kWindowsPlatform,
  );

  for (final kind in ['audio', 'covered audio', 'video']) {
    testWidgets(
      'single $kind card plays temporarily and offers platform-specific actions',
      (tester) async {
        var prepareCalls = 0;
        var playCalls = 0;
        Map<String, Object?>? snapshot;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(nativePlaybackChannel, (call) async {
          final arguments = call.arguments as Map<Object?, Object?>?;
          if (call.method == NativePlaybackMethod.prepareSession) {
            prepareCalls++;
            expect(arguments!['isTemporary'], isTrue);
            snapshot = {
              'sessionId': arguments['sessionId'],
              'path': arguments['path'],
              'uri': arguments['uri'],
              'playing': false,
              'playWhenReady': false,
              'processingState': 'ready',
              'positionMs': 0,
              'bufferedPositionMs': 0,
              'volume': 1.0,
            };
            return {'ok': true, 'value': snapshot};
          }
          if (call.method == NativePlaybackMethod.play) {
            playCalls++;
            return {
              'ok': true,
              'value': {
                ...snapshot!,
                'playing': true,
                'playWhenReady': true,
                'transportCommandId': arguments!['transportCommandId'],
              },
            };
          }
          return {'ok': true, 'value': null};
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(nativePlaybackChannel, null),
        );
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: kind == 'covered audio'
              ? null
              : _NoCoverArtworkCacheService(),
          providedNativePlaybackRepository: NativePlaybackRepository(
            bridge: NativePlaybackBridge.instance,
          ),
        );
        addTearDown(fixture.dispose);
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('single_card_'),
        ))!;
        addTearDown(() async {
          // Windows decoders retain mapped source files through image caches.
          releaseRetainedCoverImages();
          PaintingBinding.instance.imageCache
            ..clear()
            ..clearLiveImages();
          // Finish deferred image disposal before deleting mapped source files.
          await tester.pump();
          await tester.runAsync(() async {
            await Future<void>.delayed(Duration.zero);
            await directory.delete(recursive: true);
          });
        });
        final track = MusicTrack(
          path: '${directory.path}/selected.${kind == 'video' ? 'mp4' : 'mp3'}',
          displayName: 'Selected $kind',
          groupKey: '__single_files__',
          groupTitle: 'Imported files',
          groupSubtitle: '',
          isSingle: true,
          isVideo: kind == 'video',
          duration: const Duration(seconds: 30),
        );
        final target = AudioDetailTarget.singleAudioFile(track.path);
        fixture.library.addTracks([track], persist: false);
        String? cover;
        if (kind == 'covered audio') {
          cover = '${directory.path}/cover.png';
          await tester.runAsync(
            () => File(cover!).writeAsBytes(
              base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
              ),
            ),
          );
        }
        await tester.runAsync(
          () => fixture.library.saveAudioDetail(
            AudioDetail.empty(target).copyWith(
              duration: track.duration,
              cardCoverPath: cover,
              cardCoverSelected: cover != null,
            ),
          ),
        );
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
        );
        await tester.pumpWidget(fixture.build(const LibraryTab()));
        await pumpUntilLibraryTreeReady(tester, fixture.library);
        await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
        await tester.pump(const Duration(milliseconds: 350));
        final title = find.text(track.displayName, findRichText: true);
        expect(title, findsOneWidget);
        final content = find.ancestor(
          of: title,
          matching: find.byType(SwipeRevealCard),
        );
        final actions = tester.widget<LibraryLikeCardActions>(
          find.descendant(of: content, matching: find.byType(LibraryLikeCardActions)),
        );
        expect(actions.onAdd, isNotNull);
        expect(actions.onPlay, isNotNull);
        expect(
          tester.getSize(content).height,
          lessThanOrEqualTo(LibraryLikeCardMetrics.rootTileHeight),
        );
        await tester.tap(title);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        for (var attempt = 0; attempt < 50 && playCalls == 0; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(prepareCalls, 1);
        expect(playCalls, 1);
        expect(find.byType(WorkDetailPage), findsNothing);
        expect(
          PathMatcher.normalize(
            fixture.playback.activeSessions.single.currentTrackPath,
          ),
          PathMatcher.normalize(track.path),
        );
        final temporarySession = fixture.playback.activeSessions.single;
        expect(temporarySession.isTemporary, isTrue);
        actions.onPlay!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(fixture.playback.activeSessions.single, same(temporarySession));
        expect(
          fixture.playback.activeSessions.where(
            (session) => !session.isTemporary,
          ),
          isEmpty,
        );
        expect(
          find.text(
            fixture.languageProvider.tr('session_created', {
              'name': track.displayName,
            }),
          ),
          findsNothing,
        );
        await tester.tap(title);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(fixture.playback.activeSessions.single, same(temporarySession));
        final card = find.ancestor(
          of: title,
          matching: find.byType(SwipeRevealCard),
        );
        final editLabel = fixture.languageProvider.tr('audio_detail_edit_info');
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            card,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(editLabel));
        } else {
          expect(
            find.descendant(
              of: card,
              matching: find.byTooltip(
                fixture.languageProvider.tr('more_actions'),
              ),
            ),
            findsNothing,
          );
          await finishLibraryTest(tester, fixture);
          await tester.pump(const Duration(seconds: 1));
          return;
        }
        await pumpUntilFound(tester, find.byType(DlsiteMetadataReviewPage));
        await tester.pumpAndSettle();
        expect(find.byType(WorkDetailPage), findsNothing);
        final durationField = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('metadata_edit_card_info_duration')),
            matching: find.byType(TextField),
          ),
        );
        expect(durationField.controller!.text, '00:00:30');
        await tester.enterText(
          find.byKey(const ValueKey('metadata_edit_audio_detail_work_title')),
          'Edited title',
        );
        await tester.tap(find.byKey(const ValueKey('dlsite_review_confirm')));
        await pumpUntilNotFound(tester, find.byType(DlsiteMetadataReviewPage));
        expect(
          (await tester.runAsync(
            () => fixture.library.loadAudioDetail(target),
          ))!.detail.workTitle,
          'Edited title',
        );
        await finishLibraryTest(tester, fixture);
      },
      variant: kBothPlatforms,
    );
  }

  for (final single in [false, true]) {
    testWidgets(
      'Windows library context menu enters selection with its ${single ? 'single track' : 'root folder'} selected',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
        );
        addTearDown(fixture.dispose);
        const root = '/library/context-selection';
        final track = testMusicTrack(
          name: 'Context selection track',
          path: '$root/track.mp3',
          groupKey: root,
          groupTitle: 'Context selection work',
          isSingle: single,
        );
        fixture.runtimeGraph.library
          ..addWatchedLibrary(root, notify: false)
          ..recordLibraryEntriesForTracks(root, [track], persist: false)
          ..addTracks([track], persist: false);
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
        );
        final collections = TestCollectionStore();
        addTearDown(collections.dispose);
        await tester.pumpWidget(fixture.build(const LibraryTab(), overrides: [
          collectionStoreProvider.overrideWithValue(collections),
        ]));
        await tester.pump();
        await pumpUntilLibraryTreeReady(tester, fixture.runtimeGraph.library);
        await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
        await tester.pump(const Duration(milliseconds: 350));
        final card = find.byType(SwipeRevealCard).first;
        final originalColor = tester.widget<SwipeRevealCard>(card).closedColor;
        await tester.tap(
          card,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.text(fixture.languageProvider.tr('append_playback_queue')), findsOneWidget);
        final labels = [
          'play',
          'collection_add_playlist',
          'append_playback_queue',
          'collection_choose',
          'pin_to_top',
          'work_review_action',
          'open_containing_folder',
          'audio_detail_edit_info',
          'batch_metadata',
          'select_multiple',
        ];
        final positions = [
          for (final key in labels)
            tester.getTopLeft(find.text(fixture.languageProvider.tr(key))).dy,
        ];
        expect(positions, orderedEquals([...positions]..sort()));
        expect(positions.toSet(), hasLength(labels.length));
        await tester.tap(
          find.text(fixture.languageProvider.tr('select_multiple')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey('library_batch_selection_header')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('library_batch_collect_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('library_batch_queue_button')),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.edit_rounded), findsNothing);
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '1'}),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey(
              'library_selection_indicator_${PathMatcher.normalize(single ? track.path : root)}',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.widget<SwipeRevealCard>(card).closedColor, originalColor);
        expect(fixture.playback.activeSessions, isEmpty);
        expect(find.byType(WorkDetailPage), findsNothing);
        final deselectAll = find.byKey(
          const ValueKey('library_batch_select_all_button'),
        );
        expect(
          tester.widget<IconButton>(deselectAll).tooltip,
          fixture.languageProvider.tr('deselect_all'),
        );
        await tester.tap(deselectAll);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('library_batch_selection_header')),
          findsNothing,
        );
        await finishLibraryTest(tester, fixture);
      },
      variant: kWindowsPlatform,
    );
  }

  for (final kind in ['plain', 'covered', 'video']) {
    for (final pinned in [false, true]) {
      testWidgets(
        'single audio selection keeps content and indicators visible (kind: $kind, pinned: $pinned)',
        (WidgetTester tester) async {
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(fileCacheChannel, (call) async {
            return <String, Object?>{
              'ok': true,
              'value': call.method == FileCacheMethod.startFolderScan
                  ? false
                  : null,
            };
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(fileCacheChannel, null),
          );
          final fixture = AppRuntimeWidgetTestFixture(
            coverArtworkCacheService: _NoCoverArtworkCacheService(),
          );
          addTearDown(fixture.dispose);
          final runtimeGraph = fixture.runtimeGraph;
          const libraryPath = '/library/single-track-test';
          final singleTrack = MusicTrack(
            path: '/library/single-track-test/single.mp3',
            displayName: 'single.mp3',
            groupKey: libraryPath,
            groupTitle: 'single-track-test',
            groupSubtitle: '',
            isSingle: true,
            duration: const Duration(minutes: 2),
            manualCoverPath: kind == 'covered' ? '/test/cover.png' : null,
            isVideo: kind == 'video',
          );
          runtimeGraph.library
            ..addWatchedLibrary(libraryPath, notify: false)
            ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
              singleTrack,
            ], persist: false)
            ..addTracks(
              <MusicTrack>[singleTrack],
              persist: false,
            );
          fixture.libraryService.syncSlice(
            isInitialized: true,
            detailRevision: 0,
          );

          if (pinned) {
            await fixture.settings.toggleLibraryPathPinned(singleTrack.path);
          }

          await tester.pumpWidget(fixture.build(const LibraryTab()));
          await tester.pump();
          await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
          await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
          await tester.pump(const Duration(milliseconds: 350));

          final pinBadge = find.byKey(
            ValueKey<String>(
              'library_pinned_${PathMatcher.normalize(singleTrack.path)}',
            ),
          );
          expect(pinBadge, pinned ? findsOneWidget : findsNothing);
          expect(tester.takeException(), isNull);

          // Long press on single track to enter multi-select
          final trackFinder = find.text('single.mp3', findRichText: true);
          final card = find.ancestor(
            of: trackFinder,
            matching: find.byType(SwipeRevealCard),
          );
          final originalColor = tester
              .widget<SwipeRevealCard>(card)
              .closedColor;
          await tester.longPress(trackFinder);
          await tester.pump();
          final selectionBadge = find.byKey(
            ValueKey<String>(
              'library_selection_indicator_${PathMatcher.normalize(singleTrack.path)}',
            ),
          );
          expect(selectionBadge, findsOneWidget);
          expect(
            tester.widget<SwipeRevealCard>(card).closedColor,
            originalColor,
          );
          final selectionSurface = find
              .ancestor(of: trackFinder, matching: find.byType(Material))
              .first;
          final surface = tester.widget<Material>(selectionSurface);
          expect(surface.color, Colors.transparent);
          final paintedSurface = tester.widget<PhysicalModel>(
            find
                .descendant(
                  of: selectionSurface,
                  matching: find.byType(PhysicalModel),
                )
                .first,
          );
          expect(paintedSurface.color, surface.color);
          final tapSurface = tester.widget<InkWell>(
            find
                .ancestor(
                  of: trackFinder,
                  matching: find.byWidgetPredicate(
                    (widget) => widget is InkWell && widget.onLongPress != null,
                  ),
                )
                .first,
          );
          expect(tapSurface.highlightColor, Colors.transparent);
          final badgeFade = find
              .ancestor(
                of: selectionBadge,
                matching: find.byType(FadeTransition),
              )
              .first;
          expect(tester.widget<FadeTransition>(badgeFade).opacity.value, 0);
          await tester.pump(kAppFadeDuration);
          expect(tester.widget<FadeTransition>(badgeFade).opacity.value, 1);
          expect(trackFinder, findsOneWidget);
          expect(pinBadge, pinned ? findsOneWidget : findsNothing);
          final cardFinder = find
              .ancestor(of: trackFinder, matching: find.byType(Material))
              .first;
          final cardRect = tester.getRect(cardFinder);
          final titleRect = tester.getRect(trackFinder);
          final selectionRect = tester.getRect(selectionBadge);
          expect(selectionRect.left, lessThanOrEqualTo(titleRect.left));
          if(kind=='plain'){
 expect(selectionRect.right,lessThanOrEqualTo(titleRect.left));
 if(pinned){expect(selectionRect.overlaps(tester.getRect(pinBadge)),isFalse);}
 }else{expect(selectionRect.top,greaterThanOrEqualTo(titleRect.bottom));}
          final dynamic inkController = Material.of(
            tester.element(find.ancestor(
              of: trackFinder,
              matching: find.byWidgetPredicate(
                (widget) => widget is InkWell && widget.onLongPress != null,
              ),
            ).first),
          );
          Iterable<InteractiveInkFeature> pressHighlight() =>
              (inkController.debugInkFeatures as List<InkFeature>? ?? [])
                  .whereType<InteractiveInkFeature>()
                  .where((ink) => ink is! InkHighlight && ink.color.a > 0);
          final press = await tester.startGesture(tester.getCenter(trackFinder));
          await tester.pump(const Duration(milliseconds: 120));
          expect(pressHighlight(), hasLength(1));
          await press.up();
          await tester.pump(const Duration(milliseconds: 260));
          expect(pressHighlight(), isEmpty);
          await tester.longPress(trackFinder);
          await tester.pumpAndSettle();
          expect(cardRect.contains(selectionRect.topLeft), isTrue);
          expect(cardRect.contains(selectionRect.bottomRight), isTrue);
          if (pinned) {
            final pinRect = tester.getRect(pinBadge);
            if (kind == 'plain') {
              expect(pinRect.right, lessThan(titleRect.left));
              expect(pinRect.top, titleRect.top);
            } else {
              final position = tester.widget<Positioned>(
                find
                    .ancestor(
                      of: pinBadge,
                      matching: find.byType(Positioned),
                    )
                    .first,
              );
              expect(position.top, -2);
              expect(position.right, -2);
            }
          }
          expect(tester.takeException(), isNull);
          await tester.tap(
            find.byKey(const ValueKey('library_exit_selection_button')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(trackFinder, findsOneWidget);
          expect(selectionBadge, findsNothing);
          expect(tester.takeException(), isNull);

          await finishLibraryTest(tester, fixture);
        },
        variant: kBothPlatforms,
      );
    }
  }

  testWidgets(
    'single track without cover stays unhighlighted with compact actions',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/single-track-active-test';
      final singleTrack = MusicTrack(
        path: '$libraryPath/single.mp3',
        displayName: 'single.mp3',
        groupKey: libraryPath,
        groupTitle: 'single-track-active-test',
        groupSubtitle: '',
        isSingle: true,
      );

      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          singleTrack,
        ], persist: false)
        ..addTracks(<MusicTrack>[singleTrack], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.pump(const Duration(milliseconds: 350));

      final cardFinder = find.ancestor(
        of: find.text('single.mp3', findRichText: true),
        matching: find.byType(Material),
      );
      final card = tester.widget<Material>(cardFinder.first);
      expect(card.color, Colors.transparent);
      expect(
        find.descendant(
          of: cardFinder.first,
          matching: find.byIcon(Icons.add_circle_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: cardFinder.first,
          matching: find.byIcon(Icons.play_arrow_rounded),
        ),
        findsOneWidget,
      );
      expect(runtimeGraph.playback.activeSessions, isEmpty);

      await finishLibraryTest(tester, fixture);
    },
  );

  for (final displayMode in WorkLibraryDisplayMode.values) {
    testWidgets(
      'folder card adds to playlist and plays temporarily from its compact actions in $displayMode',
      (tester) async {
        setTestViewport(tester, const Size(400, 800));
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _NoCoverArtworkCacheService(),
        );
        addTearDown(fixture.dispose);
        fixture.playback.detachCommandPort();
        const root = '/library/compact-actions';
        final tracks = [
          for (var i = 0; i < 2; i++)
            MusicTrack(
              path: '$root/track$i.mp3',
              displayName: 'Compact action track $i',
              groupKey: root,
              groupTitle: 'Compact actions',
              groupSubtitle: '',
              isSingle: false,
            ),
        ];
        fixture.library.addWatchedFolder(root, notify: false);
        fixture.library.addTracks(tracks, persist: false);
        fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);
        final folder = FolderNode('Compact actions', root)
          ..addChildren(tracks.map(TrackNode.new));
        Widget buildCard(bool selectionMode) => LibraryFolderNodeWidget(
          folder: folder,
          displayMode: displayMode,
          initiallyExpanded: false,
          searchQuery: '',
          isSelectionMode: selectionMode,
        );
        await tester.pumpWidget(fixture.build(buildCard(false)));
        await tester.pump(const Duration(milliseconds: 350));
        final actionsFinder = find.byType(LibraryLikeCardActions);
        final actions = tester.widget<LibraryLikeCardActions>(actionsFinder);
        expect(actions.onAdd, isNotNull);
        expect(actions.onPlay, isNotNull);
        await tester.tap(
          find.descendant(
            of: actionsFinder,
            matching: find.byTooltip(fixture.languageProvider.tr('play')),
          ),
        );
        for (
          var attempt = 0;
          attempt < 50 && fixture.playback.activeSessions.isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        final temporary = fixture.playback.activeSessions.single;
        expect(temporary.isTemporary, isTrue);
        expect(temporary.customQueueTracks, hasLength(tracks.length));
        expect(find.byType(WorkDetailPage), findsNothing);
        await tester.tap(
          find.descendant(
            of: actionsFinder,
            matching: find.byTooltip(fixture.languageProvider.tr('add')),
          ),
        );
        await tester.pump();
        expect(fixture.playback.activeSessions, hasLength(2));
        expect(
          fixture.playback.activeSessions.where(
            (session) => !session.isTemporary,
          ),
          hasLength(1),
        );
        expect(fixture.playback.activeSessions.contains(temporary), isTrue);
        await tester.pumpWidget(fixture.build(buildCard(true)));
        await tester.pump(const Duration(milliseconds: 350));
        final disabled = tester.widget<LibraryLikeCardActions>(actionsFinder);
        expect(disabled.onAdd, isNull);
        expect(disabled.onPlay, isNull);
        await finishLibraryTest(tester, fixture);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'root folder card tap opens WorkDetailPage and does not expand folder tree inline',
    (WidgetTester tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final runtimeGraph = fixture.runtimeGraph;
      const libraryPath = '/library/Works/Work_A';
      final track1 = MusicTrack(
        path: '/library/Works/Work_A/Disc1/track1.mp3',
        displayName: 'track1.mp3',
        groupKey: libraryPath,
        groupTitle: 'Work_A',
        groupSubtitle: '',
        isSingle: false,
        duration: const Duration(minutes: 2),
      );

      runtimeGraph.library
        ..addWatchedLibrary(libraryPath, notify: false)
        ..recordLibraryEntriesForTracks(libraryPath, <MusicTrack>[
          track1,
        ], persist: false)
        ..addTracks(<MusicTrack>[track1], persist: false);
      fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

      await tester.pumpWidget(fixture.build(const LibraryTab()));
      await tester.pump();
      await pumpUntilLibraryTreeReady(tester, runtimeGraph.library);
      await pumpUntilNotFound(tester, find.byType(LibraryLikeSkeletonCard));
      await tester.pump(const Duration(milliseconds: 350));

      final rootFolderFinder = find.text('Work_A', findRichText: true);
      expect(rootFolderFinder, findsOneWidget);
      final card = find.ancestor(
        of: rootFolderFinder,
        matching: find.byType(SwipeRevealCard),
      );
      expect(card, findsOneWidget);
      expect(
        find.ancestor(of: card, matching: find.bySubtype<InkWell>()),
        findsNothing,
      );
      expect(
        find.descendant(of: card, matching: find.bySubtype<InkWell>()),
        findsWidgets,
      );

      // Card is not an ExpansionTile
      final expansionTileFinder = find.ancestor(
        of: rootFolderFinder,
        matching: find.byType(ExpansionTile),
      );
      expect(expansionTileFinder, findsNothing);

      // Tap card
      await tester.tap(rootFolderFinder);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Navigated to WorkDetailPage
      expect(find.byType(WorkDetailPage), findsOneWidget);
      await finishLibraryTest(tester, fixture);
    },
  );

  testWidgets('LibraryEditPage header ellipsizes long folder name on narrow screen', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    const longName =
        'Very_Long_Library_Folder_Name_That_Must_Ellipsize_Without_Overflow';
    await tester.pumpWidget(
      fixture.build(const LibraryEditPage(libraryPath: '/audio/$longName')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text(longName), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finishLibraryTest(tester, fixture);
  });
}
