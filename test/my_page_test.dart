import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart'
    show WorkDetailPage;
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart'
    show AsmrWorkInfo, AsmrWorkEdition;
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/ui/app_design_tokens.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/features/asmr/application/asmr_request_cancellation.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'package:doujin_audio/core/ui/app_styles.dart' show AppControlMetrics;
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'dart:async';
import 'dart:math';
import 'package:doujin_audio/app/application/my_works.dart';
import 'package:doujin_audio/features/work_collection/domain/collection_work.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_tile.dart';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/app/presentation/item_actions.dart';
import 'package:doujin_audio/app/presentation/listening_time_chart.dart';
import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/app/presentation/my_page.dart';
import 'package:doujin_audio/core/widgets/voice_actor_label.dart';
import 'package:doujin_audio/app/presentation/my_tag_management_page.dart';
import 'package:doujin_audio/app/state/listening_activity_provider.dart';
import 'package:doujin_audio/core/app_language.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_background.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_theme.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/core/media/path_display.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/features/player/application/listening_activity_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/playback_usage.dart';
import 'package:doujin_audio/features/settings/application/settings_state.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart' show AppSearchCapsule;
import 'package:doujin_audio/core/widgets/app_search_suggestions.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/core/widgets/playlist_icon.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

Future<void> _pumpMyPage(
  WidgetTester tester,
  AppRuntimeWidgetTestFixture fixture, {
  Widget page = const MyPage(tabIndex: 3),
  TargetPlatform? platform,
  ThemeProvider? themeProvider,
  AsmrLibraryController? controller,
  bool emptyActivity = false,
  List<Override> overrides = const [],
}) => tester.pumpWidget(
  fixture.build(
    platform == null ? page : Theme(data: ThemeData(platform: platform), child: page),
    themeProvider: themeProvider,
    overrides: [
      if (controller != null)
        asmrLibraryControllerProvider.overrideWithValue(controller),
      if (emptyActivity)
        listeningActivityProvider.overrideWith(
          (ref) => Stream.value(const ListeningActivityView()),
        ),
      ...overrides,
    ],
  ),
);

Future<void> _tapAndWaitForAsync(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await pumpAndSettleWithAsync(tester);
}

Finder _byKey(String key) => find.byKey(ValueKey<String>(key));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppPreferences.init();
  });

  test(
    'fresh picks take precedence over history and collection membership',
    () {
      final works = [
        for (final id in [123456, 234567, 345678])
          MyWork(
            CollectionWork.online(
              AsmrWork.fromJson({
                'id': id,
                'sourceId': 'RJ$id',
                'title': 'New $id',
              }),
            ),
          ),
      ];
      final pick = pickPersonalWork(
        works,
        {works.first.listeningKey},
        (work) => work == works[1].work,
        null,
        Random(1),
        const [[], [], []],
      );
      expect(pick, same(works.last));
    },
  );

  testWidgets(
    'work counts merge RJ records and multi-select spans local and online works',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final controller = _InterestController(createTestAsmrServices());
      addTearDown(fixture.dispose);
      addTearDown(controller.dispose);
      final track = testMusicTrack(
        path: '/library/RJ123456/01.mp3',
        groupKey: '/library/RJ123456',
        groupTitle: 'RJ123456',
        name: '01',
      );
      fixture.library.addWatchedFolder(track.groupKey, notify: false);
      fixture.library.addTracks([track], persist: false);
      await tester.runAsync(fixture.library.ensureCardSnapshot);
      final target = fixture.library.audioDetailTargetForTrack(track);
      fixture.library.detailCacheService.markChanged(
        AudioDetail.empty(target).copyWith(
          rjCode: 'RJ123456',
          listenStatus: WorkListenStatus.listening,
          reviewUpdatedAt: DateTime(2026),
        ),
      );
      final online = AsmrWork.fromJson(const {
        'id': 123456,
        'sourceId': 'RJ123456',
        'title': 'Online',
      });
      controller.reviewed = [
        online.copyWith(listenStatus: WorkListenStatus.marked, reviewUpdatedAt: DateTime(2025)),
        AsmrWork.fromJson(const {
          'id': 234567,
          'title': 'Other',
          'sourceId': 'RJ234567',
        }).copyWith(listenStatus: WorkListenStatus.marked),
        AsmrWork.fromJson(const {
          'id': 345678,
          'title': 'Rated',
          'sourceId': 'RJ345678',
        }).copyWith(userRating: 4),
      ];
      final grid = debugDefaultTargetPlatformOverride == TargetPlatform.windows;
      setTestViewport(tester, grid ? const Size(960, 760) : const Size(360, 760));
      await _pumpMyPage(
        tester,
        fixture,
        overrides: [
          workLibraryDisplayModeProvider.overrideWithValue(
            grid ? WorkLibraryDisplayMode.grid : WorkLibraryDisplayMode.list,
          ),
          asmrLibraryControllerProvider.overrideWithValue(controller),
          asmrPlaybackCoordinatorProvider.overrideWithValue(
            AsmrPlaybackCoordinator(source: controller, launcher: fixture.playback),
          ),
        ],
      );
      await pumpAndSettleWithAsync(tester);
      await _tapAndWaitForAsync(tester, _byKey('my-shortcut-listening'));
      final all = _byKey('my-filter-all');
      final filters = [
        all,
        for (final status in WorkListenStatus.values)
          find.byKey(ValueKey('my-filter-${status.name}')),
      ];
      final bounds = filters.map(tester.getRect).toList();
      final columns = grid ? 6 : 3;
      final card = tester.getRect(find.ancestor(of: all, matching: find.byType(Card)));
      expect(bounds.first.left - card.left, closeTo(4, .1));
      expect(bounds.first.top - card.top, closeTo(4, .1));
      expect(card.right - bounds.last.right, closeTo(4, .1));
      expect(card.bottom - 16 - bounds.last.bottom, closeTo(4, .1));
      for (final (index, rect) in bounds.indexed) {
        expect(rect.width, closeTo(bounds.first.width, .1));
        expect(rect.top, closeTo(index < columns ? bounds.first.top : bounds.first.bottom + 4, .1));
      }
      Color? fill(Finder item) => tester
          .widget<Material>(find.ancestor(of: item, matching: find.byType(Material)).first).color;
      final listening = _byKey('my-filter-listening');
      expect(fill(listening), isNot(Colors.transparent));
      expect(fill(all), Colors.transparent);
      expect(find.descendant(of: all, matching: find.text('2')), findsOneWidget);
      expect(
        tester.widget<CollectionWorkTile>(find.byType(CollectionWorkTile)).work.isLocal,
        isTrue,
      );
      await _tapAndWaitForAsync(tester, all);
      expect(fill(all), isNot(Colors.transparent));
      expect(fill(listening), Colors.transparent);
      expect(find.byType(CollectionWorkTile), findsNWidgets(2));
      final actions = tester.widgetList<LibraryLikeCardActions>(
        find.byType(LibraryLikeCardActions),
      );
      expect(actions, hasLength(2));
      expect(actions.every((action) => action.compact == grid), isTrue);
      final cards = find.byType(CollectionWorkTile);
      if (grid) {
        expect(tester.getTopLeft(cards.first).dy, tester.getTopLeft(cards.last).dy);
      } else {
        expect(tester.getBottomLeft(cards.first), tester.getTopLeft(cards.last));
      }
      for (final card in [cards.first, cards.last]) {
        final local = tester.widget<CollectionWorkTile>(card).work.isLocal;
        expect(
          find.descendant(
            of: card,
            matching: find.text(
              fixture.languageProvider.tr(local ? 'collection_local' : 'collection_online'),
            ),
          ),
          findsOneWidget,
        );
      }
      Set<ItemAction> batchActions() => tester.widget<ItemActionBar>(find.byType(ItemActionBar))
          .actions.map((command) => command.action).toSet();
      void checkSource(Finder card) {
        final local = tester.widget<CollectionWorkTile>(card).work.isLocal;
        expect(batchActions(), contains(ItemAction.review));
        for (final action in [
          ItemAction.metadata,
          ItemAction.pin,
          ItemAction.remove,
        ]) {
          expect(batchActions().contains(action), local);
        }
      }

      Future<void> selectCard(Finder card) async {
        await tester.tap(card, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await pumpAndSettleWithAsync(tester);
        final local = tester.widget<CollectionWorkTile>(card).work.isLocal;
        for (final action in [
          ItemAction.metadata,
          ItemAction.pin,
          ItemAction.remove,
          ItemAction.editInfo,
        ]) {
          expect(
            find.text(fixture.languageProvider.tr(action.label)),
            local ? findsOneWidget : findsNothing,
          );
        }
        await _tapAndWaitForAsync(tester, find.text(fixture.languageProvider.tr('select_multiple')));
      }

      final selectAll = _byKey('my_batch_select_all_button');
      Iterable<bool> selection() => tester
          .widgetList<CollectionWorkTile>(cards).map((tile) => tile.selected);
      await selectCard(cards.first);
      expect(selection(), [true, false]);
      checkSource(cards.first);
      final disabled = tester.widgetList<LibraryLikeCardActions>(
        find.byType(LibraryLikeCardActions),
      );
      expect(disabled, hasLength(2));
      expect(disabled.every((a) => a.onPlay == null && a.onAdd == null), isTrue);
      await _tapAndWaitForAsync(tester, selectAll);
      expect(selection(), [true, true]);
      expect(batchActions(), containsAll([ItemAction.play, ItemAction.queue, ItemAction.playlist]));
      expect(
        batchActions().difference({
          ItemAction.play,
          ItemAction.playlist,
          ItemAction.queue,
          ItemAction.collect,
        }),
        isEmpty,
      );
      final queue = _byKey('my_batch_queue_button');
      if (queue.evaluate().isEmpty) {
        await _tapAndWaitForAsync(tester, _byKey('my_batch_more_button'));
        await tester.tap(find.text(fixture.languageProvider.tr('append_playback_queue')));
      } else {
        await tester.tap(queue);
      }
      await pumpAndSettleWithAsync(tester);
      expect(_byKey('queue_target_new'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await pumpAndSettleWithAsync(tester);
      expect(selection(), [true, true]);
      await _tapAndWaitForAsync(tester, cards.first);
      expect(selection(), [false, true]);
      checkSource(cards.last);
      if (grid) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.binding.handlePopRoute();
      }
      await pumpAndSettleWithAsync(tester);
      expect(selectAll, findsNothing);
      final restored = tester.widgetList<LibraryLikeCardActions>(
        find.byType(LibraryLikeCardActions),
      );
      expect(restored, hasLength(2));
      expect(restored.every((a) => a.onPlay != null && a.onAdd != null), isTrue);
      await tester.longPress(cards.last);
      await pumpAndSettleWithAsync(tester);
      expect(selection(), [false, true]);
      await _tapAndWaitForAsync(tester, cards.last);
      expect(selectAll, findsNothing);
      await selectCard(cards.last);
      await _tapAndWaitForAsync(tester, listening);
      expect(selectAll, findsNothing);
      expect(selection(), [false]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'My retains chart position and empty recommendation until manual refresh',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final controller = _InterestController(createTestAsmrServices());
      final active = ValueNotifier(3);
      addTearDown(fixture.dispose);
      addTearDown(controller.dispose);
      addTearDown(active.dispose);
      for (final tags in [
        controller.state,
        controller.voices,
        controller.circles,
      ]) {
        for (var i = 0; i < 20; i++) {
          final key = tags.resolve('Tag $i');
          tags.setInterested(key, true);
          tags.learned[key] = i + 1.0;
        }
      }
      setTestViewport(tester, const Size(390, 640));
      await _pumpMyPage(
        tester,
        fixture,
        page: MyPage(tabIndex: 3, activeTabIndexListenable: active),
        controller: controller,
        emptyActivity: true,
      );
      await pumpAndSettleWithAsync(tester);
      final tr = fixture.languageProvider.tr;
      final placeholder = _byKey('my-banner-placeholder');
      final refresh = find.byTooltip(tr('my_refresh'));
      final banner = find.ancestor(of: refresh, matching: find.byType(Card));
      final bannerTitle = find.text(tr('my_random'));
      expect(tester.getSize(refresh), const Size.square(32));
      expect(
        tester.getRect(bannerTitle).top - tester.getRect(banner).top,
        closeTo(
          tester.getRect(bannerTitle).left - tester.getRect(banner).left,
          0.1,
        ),
      );
      expect(
        tester.getCenter(refresh).dy,
        closeTo(tester.getCenter(bannerTitle).dy, 0.5),
      );
      expect(find.descendant(of: placeholder, matching: find.byType(Slider)), findsNothing);
      expect(find.descendant(of: placeholder, matching: find.byType(IconButton)), findsNothing);
      expect(find.text(tr('my_no_works')), findsOneWidget);
      expect(controller.recommendationReads, 1);
      controller.picks = [
        AsmrWork.fromJson(const {
          'id': 123456,
          'title': 'Pick 123456',
          'sourceId': 'RJ123456',
        }),
      ];
      final outer = tester
          .widget<CustomScrollView>(find.byKey(const PageStorageKey('my-section-0'))).controller!;
      outer.jumpTo(300);
      await pumpAndSettleWithAsync(tester);
      final bars = _byKey('listening-chart-bars');
      ScrollPosition chartPosition() => tester
          .state<ScrollableState>(
            find.descendant(of: bars, matching: find.byType(Scrollable)),
          ).position;
      final before = chartPosition();
      before.jumpTo(105);
      await tester.pumpAndSettle();
      outer.jumpTo(outer.position.maxScrollExtent);
      await pumpAndSettleWithAsync(tester);
      expect(bars.hitTestable(), findsNothing);
      outer.jumpTo(300);
      await tester.pump();
      expect(chartPosition(), same(before));
      expect(chartPosition().pixels, closeTo(105, .1));
      outer.jumpTo(0);
      await pumpAndSettleWithAsync(tester);
      active.value = 2;
      await pumpAndSettleWithAsync(tester);
      active.value = 3;
      await pumpAndSettleWithAsync(tester);
      expect(controller.recommendationReads, 1);
      expect(placeholder, findsOneWidget);
      await _tapAndWaitForAsync(tester, refresh);
      expect(controller.recommendationReads, 2);
      expect(find.text('Pick 123456'), findsOneWidget);
      expect(find.descendant(of: banner, matching: find.byType(Slider)), findsOneWidget);
      await tester.tap(find.byTooltip(tr('next_track')));
      await tester.pumpAndSettle();
      outer.jumpTo(outer.position.maxScrollExtent);
      await pumpAndSettleWithAsync(tester);
      outer.jumpTo(0);
      await pumpAndSettleWithAsync(tester);
      await _tapAndWaitForAsync(tester, find.text(tr('my_tags')));
      expect(banner, findsNothing);
      await _tapAndWaitForAsync(tester, find.text(tr('work_status_all')));
      final chartState = tester.state(find.byType(ListeningTimeChart));
      for (final width in [1100.0, 320.0, 390.0]) {
        tester.view.physicalSize = Size(width, 640);
        await pumpAndSettleWithAsync(tester);
        expect(tester.state(find.byType(ListeningTimeChart)), same(chartState));
        expect(find.text('Track B'), findsOneWidget);
        expect(controller.recommendationReads, 2);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'recommendation uses the displayed remote cover for its palette and blur',
    (tester) async {
      const url = 'https://example.org/recommendation.png';
      final cover = File('assets/icons/app_mark_light.png').absolute;
      final catalog = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: catalog,
        remoteCoverDownloader: (source) async => source == url ? cover.path : null,
      );
      final fixture = AppRuntimeWidgetTestFixture(coverArtworkCacheService: cache);
      final controller = _InterestController(createTestAsmrServices())
        ..picks = [
          AsmrWork.fromJson(const {
            'id': 123456,
            'title': 'Cover palette',
            'thumbnailUrl': url,
          }),
        ];
      addTearDown(catalog.dispose);
      addTearDown(controller.dispose);
      addTearDown(fixture.dispose);
      await _pumpMyPage(tester, fixture, controller: controller);
      await pumpAndSettleWithAsync(tester);
      final detail = find.byType(SessionDetailTheme);
      final palette = tester.widget<SessionDetailTheme>(detail);
      final blur = tester.widget<SessionDetailBlurredCoverBackground>(
        find.byType(SessionDetailBlurredCoverBackground),
      );
      expect(blur.coverPathFuture, same(palette.coverPathFuture));
      expect(blur.isolateLayers, isFalse);
      final bannerCard = tester.widget<Card>(
        find.ancestor(of: detail, matching: find.byType(Card)).first,
      );
      expect(bannerCard.clipBehavior, Clip.none);
      expect(
        find.ancestor(of: detail, matching: find.byType(ClipRRect)),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.descendant(
          of: find.byType(SessionDetailBlurredCoverBackground),
          matching: find.byType(RepaintBoundary),
        ),
        findsNothing,
      );
      expect(await palette.coverPathFuture, cover.path);
      final base = Theme.of(tester.element(detail)).colorScheme.primary;
      final slider = find.descendant(of: detail, matching: find.byType(Slider));
      Color primary() => Theme.of(tester.element(slider)).colorScheme.primary;
      for (var i = 0; i < 100 && primary() == base; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(primary(), isNot(base));
      expect(SliderTheme.of(tester.element(slider)).activeTrackColor, primary());
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'blurred recommendation card has no bright bottom seam or corner bleed when scrolled',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final capture = GlobalKey();
      final cardKey = GlobalKey();
      final whiteCover = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawRect(
          const Rect.fromLTWH(0, 0, 64, 64),
          Paint()..color = const Color(0xFFFFFFFF),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(64, 64);
        picture.dispose();
        return image;
      });
      addTearDown(() => whiteCover?.dispose());

      for (final dpr in [1.25, 1.5, 2.0, 2.75]) {
        setTestViewport(tester, const Size(360, 480), dpr: dpr);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true).copyWith(
              scaffoldBackgroundColor: const Color(0xFF101216),
            ),
            home: RepaintBoundary(
              key: capture,
              child: Scaffold(
                body: CustomScrollView(
                  controller: scroll,
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 40.3, 16, 400),
                      sliver: SliverToBoxAdapter(
                        child: Card(
                          key: cardKey,
                          clipBehavior: Clip.none,
                          margin: const EdgeInsets.only(bottom: 16),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: SizedBox(
                              height: 173.375,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  SessionDetailBlurredCoverBackground(
                                    isDark: true,
                                    requestKey: ('white', dpr),
                                    coverPathFuture: Future<String?>.value(),
                                    initialCoverPath: null,
                                    coverPreview: whiteCover,
                                    isolateLayers: false,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        for (final offset in [0.0, 0.2, 0.4, 1.3, 12.7]) {
          scroll.jumpTo(offset);
          await tester.pumpAndSettle();
          final cardRect = tester.getRect(find.byKey(cardKey));
          await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(capture),
            );
            final image = await boundary.toImage(pixelRatio: dpr);
            try {
              final bytes = (await image.toByteData())!;
              int redAt(int x, int y) =>
                  bytes.getUint8((y * image.width + x) * 4);
              final centerX = (cardRect.center.dx * dpr).round();
              final leftCornerX = (cardRect.left * dpr).floor() + 1;
              final interiorRow = ((cardRect.bottom - 10) * dpr).round();
              final interiorRed = redAt(centerX, interiorRow);
              final lastRow = (cardRect.bottom * dpr).ceil() - 1;
              for (var row = lastRow - 1; row <= lastRow + 1; row++) {
                expect(
                  redAt(centerX, row),
                  lessThanOrEqualTo(interiorRed + 3),
                  reason:
                      'Bright bottom seam at DPR $dpr, scroll $offset, row $row',
                );
                expect(
                  redAt(leftCornerX, row),
                  lessThanOrEqualTo(24),
                  reason:
                      'Corner bleed outside rounded card at DPR $dpr, scroll $offset, row $row',
                );
              }
            } finally {
              image.dispose();
            }
          });
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'banner actions follow the displayed work and stay in one row',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final controller = _InterestController(createTestAsmrServices());
      controller.picks = [
        for (final id in [123456, 234567])
          AsmrWork.fromJson({
            'id': id,
            'sourceId': 'RJ$id',
            'title': 'Pick $id',
          }),
      ];
      final store = TestCollectionStore();
      addTearDown(fixture.dispose);
      addTearDown(controller.dispose);
      addTearDown(store.dispose);
      setTestViewport(tester, const Size(360, 760));
      await _pumpMyPage(
        tester,
        fixture,
        controller: controller,
        overrides: [collectionStoreProvider.overrideWithValue(store)],
      );
      await pumpAndSettleWithAsync(tester);
      final tr = fixture.languageProvider.tr;
      Finder action(String key) => find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == tr(key),
      );
      final actions = [
        for (final key in [
          'previous_track',
          'play',
          'next_track',
          'collection_add_playlist',
          'collection_collect',
        ])
          action(key),
      ];
      final centers = actions.map(tester.getCenter).toList();
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i].dx, greaterThan(centers[i - 1].dx));
        expect(centers[i].dy, closeTo(centers.first.dy, 1));
      }
      expect(tester.widget<IconButton>(actions.first).onPressed, isNull);
      await tester.tap(action('next_track'));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(action('next_track')).onPressed, isNull);
      expect(find.text('Track B'), findsOneWidget);
      final first = tester.widget<Text>(find.textContaining('Pick ')).data!;
      await _tapAndWaitForAsync(tester, action('my_refresh'));
      expect(find.text(first), findsNothing);
      expect(find.text('Track A'), findsOneWidget);
      await _tapAndWaitForAsync(tester, action('collection_collect'));
      expect(find.byIcon(Icons.create_new_folder_rounded), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'voice avatars navigate from overview and select whole chips',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final controller = _InterestController(createTestAsmrServices());
      addTearDown(fixture.dispose);
      addTearDown(controller.dispose);
      for (var i = 0; i < 20; i++) {
        final key = controller.voices.resolve('Voice actor $i');
        controller.voices.setInterested(key, true);
        controller.voices.learned[key] = 100.0 - i;
      }
      setTestViewport(tester, const Size(360, 800));
      await _pumpMyPage(tester, fixture, controller: controller, emptyActivity: true);
      await pumpAndSettleWithAsync(tester);
      final page = find.byKey(const PageStorageKey('my-section-0'));
      await tester.drag(page, const Offset(0, -540));
      await tester.pumpAndSettle();
      final overview = find.byType(VoiceActorLabel).first;
      await tester.ensureVisible(overview);
      await tester.pumpAndSettle();
      Finder avatar(Finder parent) =>
          find.descendant(of: parent, matching: find.byType(ClipOval));
      expect(tester.getSize(avatar(overview)), const Size.square(24));
      await _tapAndWaitForAsync(tester, avatar(overview));
      final chips = find.byType(AppElementChip);
      final tops = {
        for (var i = 0; i < chips.evaluate().length; i++)
          tester.getTopLeft(chips.at(i)).dy,
      };
      final windows = Theme.of(tester.element(chips.first)).platform == TargetPlatform.windows;
      expect(tops, hasLength(windows ? 2 : 3));
      final other = chips.at(1);
      expect(tester.getSize(avatar(other)), const Size.square(22));
      expect(tester.widget<AppElementChip>(other).selected, isFalse);
      await _tapAndWaitForAsync(tester, avatar(other));
      expect(tester.widget<AppElementChip>(other).selected, isTrue);
      final selected = tester.widget<AppElementChip>(other).label;
      expect(find.text(selected), findsNWidgets(2));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'My folds interests by row and keeps a selected manual interest visible',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final controller = _InterestController(createTestAsmrServices());
      addTearDown(fixture.dispose);
      addTearDown(controller.dispose);
      for (var index = 0; index < 20; index++) {
        final key = controller.state.resolve('Long interest name $index');
        controller.state.setInterested(key, true);
        controller.state.learned[key] = index + 2.0;
      }
      setTestViewport(tester, const Size(360, 800));
      await _pumpMyPage(tester, fixture, controller: controller, emptyActivity: true);
      await pumpAndSettleWithAsync(tester);
      final tr = fixture.languageProvider.tr;
      final all = _byKey('my-all-tags');
      await tester.drag(find.byKey(const PageStorageKey('my-section-0')), const Offset(0, -420));
      await tester.pumpAndSettle();
      await tester.ensureVisible(all);
      await tester.pumpAndSettle();
      await _tapAndWaitForAsync(tester, all);
      final chips = find.byType(AppElementChip);
      final tops = {
        for (var i = 0; i < chips.evaluate().length; i++)
          tester.getTopLeft(chips.at(i)).dy,
      };
      expect(
        tops,
        hasLength(
          Theme.of(tester.element(chips.first)).platform ==
                  TargetPlatform.windows
              ? 2
              : 3,
        ),
      );
      await tester.tap(find.text(tr('expand')));
      await tester.pumpAndSettle();
      expect(chips, findsNWidgets(21));
      await tester.ensureVisible(chips.last);
      await tester.pumpAndSettle();
      final selected = tester.widget<AppElementChip>(chips.last).label;
      await _tapAndWaitForAsync(tester, chips.last);
      expect(selected, 'Sleep');
      expect(
        tester.widgetList<AppElementChip>(chips).singleWhere((c) => c.selected).label,
        selected,
      );
      expect(find.text('${tr('my_related')} · $selected'), findsOneWidget);
      expect(chips, findsNWidgets(21));
      final collapse = find.text(tr('collapse'));
      await tester.ensureVisible(collapse);
      await tester.pumpAndSettle();
      await _tapAndWaitForAsync(tester, collapse);
      expect(find.text(selected).hitTestable(), findsOneWidget);
      expect(tester.widget<AppElementChip>(chips.first).selected, isTrue);
      expect(find.text(tr('expand')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'My overview adapts status rows and long localized labels at larger text sizes',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      setTestViewport(tester, const Size(320, 1000));
      await _pumpMyPage(
        tester,
        fixture,
        page: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: const MyPage(tabIndex: 3),
          ),
        ),
        emptyActivity: true,
      );
      await pumpAndSettleWithAsync(tester);
      final first = _byKey('my-shortcut-marked');
      final last = _byKey('my_collections_button');
      expect(
        find.descendant(of: last, matching: find.byIcon(Icons.folder_special_rounded)),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Material>(find.ancestor(of: last, matching: find.byType(Material)).first).color,
        AppDesignTokens.of(tester.element(last)).warningContainer,
      );
      for (final language in [AppLanguage.en, AppLanguage.ja, AppLanguage.zh]) {
        await fixture.languageProvider.setLanguage(language);
        for (final width in [320.0, 760.0, 1280.0]) {
          tester.view.physicalSize = Size(width, 1000);
          await pumpAndSettleWithAsync(tester);
          expect(find.text(fixture.languageProvider.tr('my_folders')), findsOneWidget);
          final delta = tester.getTopLeft(last).dy - tester.getTopLeft(first).dy;
          expect(delta, width < 752 ? greaterThan(48) : closeTo(0, .1));
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'My body slides with main navigation while the header stays fixed',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final index = ValueNotifier(0);
      addTearDown(fixture.dispose);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        fixture.build(
          AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            separateHeader: true,
            itemCount: 2,
            itemBuilder: (_, i) => i == 0
                ? MyPage(tabIndex: 0, activeTabIndexListenable: index)
                : const AppPageContentTransition(child: SizedBox.expand()),
          ),
        ),
      );
      await pumpAndSettleWithAsync(tester);
      final banner = _byKey('my-banner-placeholder');
      final header = find.byType(TopPageHeader);
      final origin = tester.getTopLeft(banner);
      final headerOrigin = tester.getTopLeft(header);
      index.value = 1;
      await tester.pump(); // Lay out the new destination before motion starts.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(tester.getTopLeft(banner).dx, lessThan(origin.dx));
      expect(tester.getTopLeft(header), headerOrigin);
      await pumpAndSettleWithAsync(tester);
      expect(banner, findsNothing);
      index.value = 0;
      await pumpAndSettleWithAsync(tester);
      expect(tester.getTopLeft(banner), origin);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets('returning to My reuses unchanged listening activity', (tester) async {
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
        overrides: [listeningActivityServiceProvider.overrideWithValue(activity)],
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
    'confirmed playback updates history on the history page',
    (tester) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        notificationsChannel,
        (_) async => {'ok': true},
      );
      addTearDown(() => messenger.setMockMethodCallHandler(notificationsChannel, null));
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
          const MyHistoryPage(),
          overrides: [listeningActivityServiceProvider.overrideWithValue(activity)],
        ),
      );
      await pumpUntilUiIdle(tester);
      await pumpAndSettleWithAsync(tester);
      expect(find.text(fixture.languageProvider.tr('my_no_history')), findsOneWidget);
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
      expect(_byKey('my-history-card-recent'), findsOneWidget);
      expect(find.text(fixture.languageProvider.tr('my_no_history')), findsNothing);

      playback.handleNativeSnapshot(snapshot);
      await tester.pump(const Duration(seconds: 1));
      expect(usageReads, readsBeforePlayback + 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets('report resolves pathless RJ works locally, remotely, then online', (
    tester,
  ) async {
    setTestViewport(tester, const Size(1000, 1400));
    final fixture = AppRuntimeWidgetTestFixture();
    final online = _HistoryOnline(createTestAsmrServices());
    addTearDown(fixture.dispose);
    addTearDown(online.dispose);
    final local = testMusicTrack(
      path: '/library/Album/RJ123456.mp3',
      name: 'Song',
      groupKey: '/library/Album',
      groupTitle: 'Album',
    );
    fixture.library.addWatchedFolder(local.groupKey, notify: false);
    fixture.library.addTracks([local], persist: false);
    final activity = _reportActivity();
    await _pumpMyPage(
      tester,
      fixture,
      page: const MyListeningReportPage(),
      controller: online,
      emptyActivity: true,
      overrides: [
        listeningDashboardServiceProvider.overrideWithValue(activity),
        remoteLibraryControllerProvider.overrideWith(
          (ref) => _ReportRemote(
            syncService: ref.watch(crossPlatformSyncServiceProvider.notifier),
          ),
        ),
      ],
    );
    await pumpAndSettleWithAsync(tester);
    expect(find.text('Album'), findsOneWidget);
    expect(find.text('Remote RJ234567'), findsOneWidget);
    final target = find.text('Online RJ345678');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final detail = tester.widget<WorkDetailPage>(find.byType(WorkDetailPage));
    expect(detail.remoteWork?.rjCode, 'RJ345678');
    expect(online.codes, ['RJ345678']);
  });

  testWidgets('history links missing tracks by the stored RJ key', (tester) async {
    final fixture = AppRuntimeWidgetTestFixture();
    final online = _HistoryOnline(createTestAsmrServices());
    addTearDown(fixture.dispose);
    addTearDown(online.dispose);
    final track = testMusicTrack(
      path: '/gone/file.mp3',
      name: 'Old track',
      groupKey: '/gone',
      groupTitle: 'Gone',
    );
    await _pumpMyPage(
      tester,
      fixture,
      page: const MyHistoryPage(),
      overrides: [
        asmrLibraryControllerProvider.overrideWithValue(online),
        listeningActivityProvider.overrideWith(
          (ref) => Stream.value(
            ListeningActivityView(
              history: [
                ListeningHistoryEntry(
                  workKey: 'local:/gone',
                  track: track.copyWith(remoteMetadata: {'rjCode': 'RJ123456'}),
                ),
                ListeningHistoryEntry(workKey: 'rj:RJ234567', track: track),
              ],
            ),
          ),
        ),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('Online RJ123456'), findsOneWidget);
    expect(find.text('Online RJ234567'), findsOneWidget);
    await tester.tap(find.text('Online RJ123456'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final detail = tester.widget<WorkDetailPage>(find.byType(WorkDetailPage)).remoteWork!;
    expect(detail.rjCode, 'RJ123456');
    expect(detail.circleName, 'Circle');
    expect(detail.voiceActors, ['Voice']);
    expect(detail.tags, ['Tag']);
    expect(online.codes, unorderedEquals(['RJ123456', 'RJ234567']));
  });

  testWidgets('history lazily appends and filters by latest date', (tester) async {
    final playbackDate = DateTime(2020, 12, 11, 13);
    final repository = _ListeningRepository.withHistory(43, newestPlayback: playbackDate);
    final activity = ListeningActivityService(
      repository: repository,
      readUsage: () async => [],
      acknowledgeUsage: (_) async {},
      resolveTrack: (_) => null,
      recordInterests: ({required batchId, required contributions}) async {},
    );
    final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
    addTearDown(fixture.dispose);
    await _pumpMyPage(
      tester,
      fixture,
      page: const MyHistoryPage(),
      overrides: [listeningActivityServiceProvider.overrideWithValue(activity)],
    );
    await pumpAndSettleWithAsync(tester);

    expect(find.byType(FileTreeRow).evaluate().length, lessThan(30));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    expect(find.text('Work 0'), findsOneWidget);
    final position = Scrollable.of(tester.element(find.byType(FileTreeRow).first)).position;
    for (var i = 0; i < 5 && find.text('Work 42').evaluate().isEmpty; i++) {
      position.jumpTo(position.maxScrollExtent);
      await pumpAndSettleWithAsync(tester);
    }
    expect(find.text('Work 42'), findsOneWidget);
    final snapshot = ProviderScope.containerOf(
      tester.element(find.byType(MyHistoryPage)),
      listen: false,
    ).read(listeningActivityProvider).requireValue;
    expect(snapshot.history.map((e) => e.workKey).toSet(), hasLength(43));
    expect(snapshot.hasMoreHistory, isFalse);
    final label = fixture.languageProvider.tr;
    await _tapAndWaitForAsync(tester, find.text(label('my_today')));
    expect(position.pixels, 0);
    expect(find.text(label('my_no_history')), findsOneWidget);
    await _tapAndWaitForAsync(tester, find.text(label('work_status_all')));
    expect(find.text('Work 0'), findsOneWidget);
  });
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
      await _pumpMyPage(
        tester,
        fixture,
        page: const MyHistoryPage(),
        overrides: [
          collectionStoreProvider.overrideWithValue(store),
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      );
      await pumpAndSettleWithAsync(tester);
      final card = _byKey('my-history-card-album');
      await tester.ensureVisible(card);
      final tr = fixture.languageProvider.tr;
      Future<void> openHistoryMenu() async {
        await tester.tap(card, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await pumpAndSettleWithAsync(tester);
        expect(find.text(tr('my_history_delete')), findsOneWidget);
        expect(find.text(tr('pin_to_top')), findsNothing);
        expect(find.text(tr('unpin_from_top')), findsNothing);
      }

      await openHistoryMenu();
      for (final key in [
        'play',
        'collection_add_playlist',
        'append_playback_queue',
        'collection_choose',
        'work_review_action',
        'open_containing_folder',
        'audio_detail_edit_info',
        'batch_metadata',
        'my_history_delete',
      ]) {
        expect(find.text(tr(key)), findsOneWidget, reason: key);
      }
      expect(find.text(tr('remove')), findsNothing);
      await _tapAndWaitForAsync(tester, find.text(tr('select_multiple')));
      expect(_byKey('history_batch_selection_header'), findsOneWidget);
      await tester.tap(_byKey('history_exit_selection_button'));
      await pumpAndSettleWithAsync(tester);
      await fixture.settingsRepository.toggleLibraryPathsPinned([
        track.groupKey,
      ]);
      await pumpAndSettleWithAsync(tester);
      await openHistoryMenu();
      await _tapAndWaitForAsync(tester, find.text(tr('my_history_delete')));
      expect(repository.history, isEmpty);
      expect(fixture.runtimeGraph.library.trackByPath(track.path), isNotNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'history pins the title and switches between filters, search and selection',
    (tester) async {
      final activity = ListeningActivityService(
        repository: _ListeningRepository.withHistory(30),
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      await _pumpMyPage(
        tester,
        fixture,
        page: const MyHistoryPage(),
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      );
      await pumpAndSettleWithAsync(tester);
      final tr = fixture.languageProvider.tr;
      final search = find.byTooltip(tr('my_history_search'));
      final clear = find.byTooltip(tr('my_clear_history'));
      final tabs = find.text(tr('work_status_all'));
      final field = find.descendant(
        of: find.byType(AppSearchCapsule),
        matching: find.byType(TextField),
      );
      final top = tester.getCenter(clear);
      expect(top.dy, lessThan(tester.getCenter(search).dy));
      expect(find.byTooltip(tr('multi_select')), findsNothing);
      expect(field, findsNothing);
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(tabs, findsNothing);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.enterText(field, 'Work 7');
      await tester.pump(const Duration(milliseconds: 200));
      await pumpAndSettleWithAsync(tester);
      expect(_byKey('my-history-card-history-0'), findsNothing);
      expect(_byKey('my-history-card-history-7'), findsOneWidget);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(tabs, findsOneWidget);
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'Work 7');
      await tester.tap(find.byTooltip(tr('clear')));
      await tester.pump(const Duration(milliseconds: 200));
      await pumpAndSettleWithAsync(tester);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();

      final first = _byKey('my-history-card-history-0');
      await tester.longPress(first);
      await tester.pumpAndSettle();
      final batchHeader = _byKey('history_batch_selection_header');
      expect(batchHeader, findsOneWidget);
      final deleteAction = find.descendant(
        of: batchHeader,
        matching: find.text(tr('my_delete_selected')),
      );
      expect(
        deleteAction.evaluate().isNotEmpty
            ? deleteAction
            : find.byTooltip(tr('my_delete_selected')),
        findsOneWidget,
      );
      expect(clear, findsNothing);
      await tester.tap(first);
      await tester.pumpAndSettle();
      await tester.tap(search);
      await tester.pumpAndSettle();
      final scroll = Scrollable.of(tester.element(first)).position;
      scroll.jumpTo(160);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(tester.getCenter(clear), top);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'classic history header close button collapses search bar instead of reopening it',
    (tester) async {
      final activity = ListeningActivityService(
        repository: _ListeningRepository.withHistory(5),
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final themeProvider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (_, _) async => true,
      );
      await themeProvider.setShapeSettings(AppShapeSettings.classicSoft);
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);
      await _pumpMyPage(
        tester,
        fixture,
        page: const MyHistoryPage(),
        themeProvider: themeProvider,
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      );
      await pumpAndSettleWithAsync(tester);

      final tr = fixture.languageProvider.tr;
      final searchToggle = find.byTooltip(tr('my_history_search'));
      final tabs = find.text(tr('work_status_all'));
      final field = find.descendant(
        of: find.byType(AppSearchCapsule),
        matching: find.byType(TextField),
      );

      expect(field, findsNothing);
      expect(tabs, findsOneWidget);

      await tester.tap(searchToggle);
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      expect(tabs, findsNothing);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(
        find.descendant(
          of: searchToggle,
          matching: find.byIcon(Icons.close_rounded),
        ),
        findsOneWidget,
      );

      await tester.tap(searchToggle);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(tabs, findsOneWidget);
      expect(
        find.descendant(
          of: searchToggle,
          matching: find.byIcon(Icons.search_rounded),
        ),
        findsOneWidget,
      );

      // Tapping outside the search field still collapses it.
      await tester.tap(searchToggle);
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      await tester.tapAt(const Offset(10, 400));
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(tabs, findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'tapping a listening day updates chart selection without opening a dialog',
    (tester) async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final yesterday = DateTime(today.year, today.month, today.day - 1);
      final repository = _ListeningRepository()
        ..days = [
          ListeningDay(date: yesterday, duration: const Duration(minutes: 45)),
          ListeningDay(date: today, duration: const Duration(minutes: 20)),
        ];
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final fixture = AppRuntimeWidgetTestFixture(listeningActivity: activity);
      addTearDown(fixture.dispose);

      await _pumpMyPage(
        tester,
        fixture,
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
        ],
      );
      await pumpAndSettleWithAsync(tester);

      final bar = find.byKey(ValueKey(yesterday));
      expect(bar, findsOneWidget);
      await tester.tap(bar);
      await tester.pumpAndSettle();

      expect(find.byType(AppDialog), findsNothing);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('listening-duration')))
            .textSpan!
            .toPlainText(),
        contains('45'),
      );
    },
    variant: kBothPlatforms,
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
      await _pumpMyPage(
        tester,
        fixture,
        page: const MyHistoryPage(),
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
          asmrLibraryControllerProvider.overrideWithValue(online),
          asmrPlaybackCoordinatorProvider.overrideWithValue(
            AsmrPlaybackCoordinator(source: online, launcher: fixture.playback),
          ),
        ],
      );
      await pumpAndSettleWithAsync(tester);
      final entry = _byKey('my-history-card-history-10');
      final marker = _byKey('my-history-time-history-10');
      final scroll = Scrollable.of(tester.element(find.byType(FileTreeRow).first)).position;
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.ensureVisible(entry);
      await tester.pump();
      expect(find.byType(FileTreeRow), findsWidgets);

      final i18n = fixture.languageProvider;
      final delete = i18n.tr('my_history_delete');
      final isWindows = Theme.of(tester.element(entry)).platform == TargetPlatform.windows;
      final deleteAction = isWindows
          ? find.text(delete)
          : find.byTooltip(delete);
      if (isWindows) {
        await tester.tap(entry, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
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
      expect(_byKey('app_dialog_surface'), findsNothing);
      expect(find.text(i18n.tr('my_history_deleted')), findsOneWidget);
      expect(entry, findsNothing);
      expect(marker, findsNothing);
      expect(repository.history.map((entry) => entry.workKey), isNot(contains('history-10')));
      await _tapAndWaitForAsync(tester, find.textContaining(i18n.tr('undo')));
      expect(repository.history.last.workKey, 'history-10');
      expect(entry, findsOneWidget);
      expect(marker, findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets('first taste projections wait for scrolling to finish', (tester) async {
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
        overrides: [asmrLibraryControllerProvider.overrideWithValue(controller)],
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
        final destinations = resolveMainDestinations(showLocalLibrary: local, showAsmrOne: remote);
        expect(destinations.length, 3 + (local ? 1 : 0) + (remote ? 1 : 0));
        expect(
          destinations.skip(destinations.length - 3).map((item) => item.type),
          [MainDestinationType.playlist, MainDestinationType.my, MainDestinationType.settings],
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
        ListeningDay(date: DateTime(2026, 10, 20), duration: const Duration(minutes: 30)),
        ListeningDay(date: DateTime(2026, 10, 22), duration: const Duration(minutes: 10)),
      ],
      ListeningInterval.day,
      now: DateTime(2026, 10, 23),
    );
    expect(periods.length, 30);
    expect(periods.last.start, DateTime(2026, 10, 23));
    expect(periods.last.duration, Duration.zero);
    expect(periods.firstWhere((p) => p.start == DateTime(2026, 10, 21)).duration, Duration.zero);
    expect(
      periods.fold<Duration>(Duration.zero, (sum, p) => sum + p.duration),
      const Duration(minutes: 40),
    );
  });

  test('weeks start Monday and group Sunday across year boundary', () {
    final periods = aggregateListeningPeriods(
      [
        ListeningDay(date: DateTime(2025, 12, 29), duration: const Duration(minutes: 4)),
        ListeningDay(date: DateTime(2026, 1, 4), duration: const Duration(minutes: 6)),
        ListeningDay(date: DateTime(2026, 1, 5), duration: const Duration(minutes: 7)),
      ],
      ListeningInterval.week,
      now: DateTime(2026, 1, 5),
    );
    expect(periods[periods.length - 2].start, DateTime(2025, 12, 29));
    expect(periods[periods.length - 2].duration, const Duration(minutes: 10));
    expect(periods.last.duration, const Duration(minutes: 7));
    expect(periods.every((period) => period.start.weekday == DateTime.monday), isTrue);
  });

  test('month and year use natural calendar boundaries', () {
    final days = [
      ListeningDay(date: DateTime(2025, 12, 31), duration: const Duration(minutes: 1)),
      ListeningDay(date: DateTime(2026), duration: const Duration(minutes: 2)),
      ListeningDay(date: DateTime(2026, 3, 31), duration: const Duration(minutes: 3)),
      ListeningDay(date: DateTime(2026, 4), duration: const Duration(minutes: 4)),
    ];
    final months = aggregateListeningPeriods(days, ListeningInterval.month, now: DateTime(2026, 4));
    expect(months.firstWhere((p) => p.start == DateTime(2026, 2)).duration, Duration.zero);
    final years = aggregateListeningPeriods(days, ListeningInterval.year, now: DateTime(2026, 4));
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
            persistentDirectory: () async => Directory('${directory.path}/artwork'),
            temporaryDirectory: () async => directory,
            filesystemImageScanner: (_, recursive) async => recursive ? [cover.path] : [],
          );
          // The library/detail pages already found the downloaded work artwork.
          expect(await cache.futureForFolder(work.path), cover.path);
          return cache;
        }))!;
        expect(cache.resolvedForTrack(track), isNull);
        final fixture = AppRuntimeWidgetTestFixture(coverArtworkCacheService: cache);
        addTearDown(() => directory.delete(recursive: true));
        addTearDown(catalog.dispose);
        addTearDown(fixture.dispose);
        fixture.libraryService.addWatchedFolder(work.path);
        fixture.libraryService.library.add(track);
        setTestViewport(tester, const Size(960, 400));
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          page: const MyHistoryPage(),
          overrides: [
            listeningActivityProvider.overrideWith(
              (ref) => Stream.value(
                ListeningActivityView(
                  history: [
                    ..._ListeningRepository.withHistory(6).history,
                    ListeningHistoryEntry(workKey: 'rj:RJ123456', track: track),
                  ],
                ),
              ),
            ),
          ],
        );
        await pumpAndSettleWithAsync(tester);
        final card = _byKey('my-history-card-rj:RJ123456');
        final position = Scrollable.of(tester.element(find.byType(FileTreeRow).first)).position;
        expect(card.hitTestable(), findsNothing);
        expect(cache.cachedFutureForPlaybackTrack(track), isNull);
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
        expect(tester.getTopLeft(card).dy, lessThan(400));
        expect(position.isScrollingNotifier.value, isTrue);
        expect(cache.cachedFutureForPlaybackTrack(track), isNull);
        await tester.pumpAndSettle();
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        final artwork = find.descendant(of: card, matching: find.byType(LocalCoverImage));
        final image = tester.widget<LocalCoverImage>(artwork);
        expect(image.path, cover.path);
        final provider = resizeFileImageIfNeeded(path: cover.path, cacheWidth: image.cacheWidth);
        addTearDown(provider.evict);
        await pumpUntilFound(
          tester,
          find.descendant(
            of: find.byWidgetPredicate((widget) => widget is Image && widget.image == provider),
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
          recordInterests: ({required batchId, required contributions}) async {},
        );
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        final interaction = UiInteractionCoordinator.instance;
        final motion = Object();
        addTearDown(() => interaction.cancelNavigation(motion));
        interaction.beginNavigation(motion);
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          controller: controller,
          overrides: [listeningActivityServiceProvider.overrideWithValue(activity)],
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(usageReads, 0);
        expect(find.byType(ListeningTimeChart), findsOneWidget);
        final title = find.text(fixture.languageProvider.tr('my_listening_time'));
        final spinner = find.descendant(
          of: find.ancestor(of: title, matching: find.byType(AppLoadingTitle)),
          matching: find.byType(CircularProgressIndicator),
        );
        expect(spinner, findsOneWidget);
        expect(tester.getRect(spinner).left, closeTo(tester.getRect(title).right + 6, .1));
        expect(tester.getCenter(spinner).dy, closeTo(tester.getCenter(title).dy, .1));
        expect(find.byType(LinearProgressIndicator), findsNothing);
        interaction.cancelNavigation(motion);
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(usageReads, 1);
        expect(spinner, findsNothing);
        final chart = tester.widget<ListeningTimeChart>(find.byType(ListeningTimeChart));
        expect(chart.days, isEmpty);
        controller.interestReads = 0;
        interaction.beginNavigation(motion);
        for (var i = 0; i < 20; i++) {
          controller.notifyListeners();
        }
        repository.days = [
          ListeningDay(date: DateTime.now(), duration: const Duration(minutes: 3)),
        ];
        await activity.refresh();
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.interestReads, 0);
        expect(tester.widget<ListeningTimeChart>(find.byType(ListeningTimeChart)), same(chart));
        interaction.cancelNavigation(motion);
        await pumpUntilUiIdle(tester);
        await pumpAndSettleWithAsync(tester);
        expect(controller.interestReads, 1);
        expect(
          tester.widget<ListeningTimeChart>(find.byType(ListeningTimeChart)).days.single.duration,
          const Duration(minutes: 3),
        );
        final readsBeforeStyleChange = usageReads;
        await _tapAndWaitForAsync(tester, _byKey('listening-style-heatmap'));
        expect(fixture.settings.listeningChartStyle, ListeningChartStyle.heatmap);
        expect(_byKey('listening-chart-heatmap'), findsOneWidget);
        expect(usageReads, readsBeforeStyleChange);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        final disposing = activity.dispose();
        await tester.pump();
        await disposing;
      },
    );

    testWidgets(
      'My initial load error leaves the skeleton and can recover on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final activity = StreamController<ListeningActivityView>();
        addTearDown(fixture.dispose);
        addTearDown(activity.close);
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          overrides: [listeningActivityProvider.overrideWith((ref) => activity.stream)],
        );
        await tester.pump(const Duration(milliseconds: 400));
        activity.addError(StateError('initial read failed'));
        await pumpAndSettleWithAsync(tester);
        expect(_byKey('my-page-skeleton'), findsNothing);
        expect(find.text(fixture.languageProvider.tr('my_retry')), findsWidgets);
        final feedback = find.byType(AppFeedbackSurface);
        expect(feedback, findsOneWidget);
        activity.add(const ListeningActivityView());
        await pumpAndSettleWithAsync(tester);
        expect(find.byType(ListeningTimeChart), findsOneWidget);
        expect(find.text(fixture.languageProvider.tr('my_retry')), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'My previews platform-specific ranked interests and opens the selected category on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _InterestController(createTestAsmrServices(), seedSleep: false);
        for (var index = 0; index < 25; index++) {
          final key = controller.state.resolve('Tag $index');
          controller.state.setInterested(key, true);
          controller.state.learned[key] = index.toDouble();
        }
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        setTestViewport(tester, const Size(960, 1000));
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          controller: controller,
          emptyActivity: true,
        );
        await pumpAndSettleWithAsync(tester);
        await tester.ensureVisible(find.text(fixture.languageProvider.tr('my_interests')));
        await pumpUntilUiIdle(tester);

        expect(find.text('Tag 24'), findsOneWidget);
        final windows = platform == TargetPlatform.windows;
        final target = windows ? 'Tag 21' : 'Tag 22';
        expect(find.text(windows ? 'Tag 20' : 'Tag 22'), findsOneWidget);
        expect(find.text(windows ? 'Tag 19' : 'Tag 21'), findsNothing);
        await tester.ensureVisible(find.text(target));
        await tester.pumpAndSettle();
        final entry = tester.widget<AppEntryInkWell>(
          find.ancestor(of: find.text(target), matching: find.byType(AppEntryInkWell)),
        );
        expect(entry.borderRadius!.topLeft.x, greaterThan(0));
        await tester.tap(find.text(target));
        await tester.pump(); // Prepare the previously unvisited category.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        final outgoing = find.byKey(const PageStorageKey('my-section-0'));
        final incoming = find.byKey(const PageStorageKey('my-section-1'));
        expect(tester.getTopLeft(outgoing).dx, lessThan(0));
        expect(tester.getTopLeft(incoming).dx, greaterThan(0));
        expect(tester.getTopRight(outgoing).dx, closeTo(tester.getTopLeft(incoming).dx, .1));
        await pumpAndSettleWithAsync(tester);
        final chips = tester.widgetList<AppElementChip>(find.byType(AppElementChip));
        expect(chips, isNotEmpty);
        expect(chips.singleWhere((c) => c.selected).label, target);
        expect(
          tester
              .getTopLeft(find.text('${fixture.languageProvider.tr('my_related')} · $target')).dx,
          closeTo(tester.getTopLeft(incoming).dx + 16, .1),
        );
        await tester.tap(find.byTooltip(fixture.languageProvider.tr('my_manage_interests')));
        await tester.pumpAndSettle();
        expect(find.text(fixture.languageProvider.tr('my_add_interest_action')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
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
          await _pumpMyPage(
            tester,
            fixture,
            page: Theme(
              data: ThemeData(platform: platform),
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MyTagManagementPage(excluded: false, type: type),
                    ),
                  ),
                  child: const Text('Open voices'),
                ),
              ),
            ),
            controller: controller,
          );
          await tester.tap(find.text('Open voices'));
          await tester.pumpAndSettle();
          final locked = tester.widget<AppElementChip>(find.byKey(ValueKey(automatic)));
          expect(locked.selected, isTrue);
          expect(locked.onPressed, isNull);
          expect(
            find.descendant(
              of: find.byKey(ValueKey(automatic)),
              matching: find.byType(VoiceActorLabel),
            ),
            type == MyInterestType.voiceActors ? findsOneWidget : findsNothing,
          );
          expect(find.byTooltip(fixture.languageProvider.tr(type.listenedKey)), findsOneWidget);
          await tester.enterText(find.byType(TextField), 'Other Voice 24');
          await tester.pump();
          final avatar = find.descendant(
            of: find.byType(AppElementChip),
            matching: find.byType(ClipOval),
          );
          if (type == MyInterestType.voiceActors) {
            expect(tester.getSize(avatar), const Size.square(20));
            await tester.tap(avatar);
          } else {
            expect(avatar, findsNothing);
            await tester.tap(find.byType(AppElementChip));
          }
          await tester.pumpAndSettle();
          expect(controller.voiceSaves + controller.circleSaves, 0);
          expect(controller.manualInterestVoiceActorKeys, isEmpty);
          await tester.tap(_byKey('my_tags_confirm'));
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
          await _pumpMyPage(
            tester,
            fixture,
            platform: platform,
            controller: controller,
            emptyActivity: true,
          );
          await pumpAndSettleWithAsync(tester);
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);

          final tab = find.text(
            fixture.languageProvider.tr(
              type == MyInterestType.voiceActors ? 'my_voices' : 'my_circles',
            ),
          );
          await tester.ensureVisible(tab);
          await tester.pumpAndSettle();
          await tester.tap(tab);
          await pumpUntilUiIdle(tester);
          await pumpAndSettleWithAsync(tester);
          Future<void> openExcluded() async {
            await tester.tap(find.byTooltip(fixture.languageProvider.tr('my_manage_interests')));
            await tester.pumpAndSettle();
            final button = find.text(fixture.languageProvider.tr('my_add_exclusion_action'));
            await tester.ensureVisible(button);
            await tester.pumpAndSettle();
            await _tapAndWaitForAsync(tester, button);
            final page = tester.widget<MyTagManagementPage>(find.byType(MyTagManagementPage));
            expect(page.type, type);
            expect(page.excluded, isTrue);
            await tester.enterText(find.byType(TextField), 'Automatic');
            await tester.pumpAndSettle();
          }

          await openExcluded();
          expect(tester.widget<AppElementChip>(find.byType(AppElementChip)).onPressed, isNotNull);
          await tester.tap(find.byType(AppElementChip));
          await tester.pump();
          expect(preferences.excluded, isEmpty);
          controller.failCreatorSave = true;
          await tester.tap(_byKey('my_tags_confirm'));
          await tester.pumpAndSettle();
          expect(find.byType(MyTagManagementPage), findsOneWidget);
          expect(tester.widget<AppElementChip>(find.byType(AppElementChip)).selected, isTrue);
          expect(preferences.excluded, isEmpty);
          controller.failCreatorSave = false;
          await _tapAndWaitForAsync(tester, _byKey('my_tags_confirm'));
          expect(preferences.excluded, {key});
          await openExcluded();
          expect(tester.widget<AppElementChip>(find.byType(AppElementChip)).selected, isTrue);
          await tester.tap(find.byType(AppElementChip));
          await tester.pageBack();
          await pumpAndSettleWithAsync(tester);
          await _tapAndWaitForAsync(tester, find.text(fixture.languageProvider.tr('confirm')).last);
          expect(preferences.excluded, {key});
          await openExcluded();
          await tester.tap(find.byType(AppElementChip));
          await tester.pump();
          await _tapAndWaitForAsync(tester, _byKey('my_tags_confirm'));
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
            final controller = _InterestController(createTestAsmrServices(), seedSleep: false);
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
            tester.view.physicalSize = Size(platform == TargetPlatform.android ? 390 : 960, 800);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await _pumpMyPage(
              tester,
              fixture,
              platform: platform,
              page: MyTagManagementPage(excluded: excluded, type: type),
              controller: controller,
            );
            await tester.pumpAndSettle();
            AppElementChip chip(String key) =>
                tester.widget<AppElementChip>(find.byKey(ValueKey(key)));
            List<String> order() => tester.widgetList<AppElementChip>(find.byType(AppElementChip))
                .map((chip) => (chip.key! as ValueKey<String>).value).toList();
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
              expect(chip(manual).muted, isFalse);
              expect(chip(secondAutomatic).onPressed, isNull);
              expect(
                find.byTooltip(fixture.languageProvider.tr(type.listenedKey)),
                findsNWidgets(2),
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

            await tester.tap(_byKey('online:2'));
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
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          page: const MyTagManagementPage(excluded: false),
          controller: controller,
        );
        await tester.pumpAndSettle();
        final header = tester.widget<TopPageHeader>(find.byType(TopPageHeader));
        expect(header.leading, isA<BackButton>());
        expect(
          find.descendant(of: find.byType(TopPageHeader), matching: find.byType(TextField)),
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
        expect(tester.widget<AppElementChip>(find.byType(AppElementChip)).selected, isFalse);
        expect(controller.state.manualInterests, {'local:sleep'});
        await tester.tap(find.byType(AppElementChip));
        await tester.pumpAndSettle();
        expect(tester.widget<AppElementChip>(find.byType(AppElementChip)).selected, isTrue);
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
        tester.view.physicalSize = Size(platform == TargetPlatform.android ? 390 : 960, 900);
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
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          page: const MyHistoryPage(),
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
        );
        await pumpAndSettleWithAsync(tester);
        final card = _byKey('my-history-card-work');
        final title = find.descendant(of: card, matching: find.byType(Text));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        final row = tester.widget<FileTreeRow>(card);
        final text = tester.widget<Text>(title);
        expect(row.titleMaxLines, 2);
        expect(text.data, workTitle);
        expect(text.maxLines, 2);
        expect(text.overflow, TextOverflow.ellipsis);
        final cover = find.descendant(of: card, matching: find.byType(CoverArtworkFrame));
        expect(tester.getSize(cover), const Size(48, 36));
        final rowBounds = tester.getRect(card);
        final coverBounds = tester.getRect(cover);
        final leftInset = coverBounds.left - rowBounds.left;
        expect(coverBounds.top - rowBounds.top, closeTo(leftInset, .1));
        expect(rowBounds.bottom - coverBounds.bottom, closeTo(leftInset, .1));
        expect(tester.getRect(cover).right, lessThan(tester.getRect(title).left));
        expect(
          tester.getSize(card).height,
          FileTreeRow.layoutHeight(
            tester.element(card),
            minHeight: row.minHeight,
            titleMaxLines: 2,
          ),
        );
        final nextCard = _byKey('my-history-card-remote-0');
        expect(tester.getSize(nextCard), tester.getSize(card));
        expect(tester.getTopLeft(nextCard), tester.getBottomLeft(card));
        final localizations = MaterialLocalizations.of(tester.element(card));
        final recentHeading = find.text(localizations.formatShortDate(recent));
        final earlierHeading = find.text(localizations.formatShortDate(previousDay));
        final firstMarker = _byKey('my-history-time-work');
        final nextMarker = _byKey('my-history-time-remote-0');
        final earlierMarker = _byKey('my-history-time-remote-1');
        final timeLabel = find.descendant(of: firstMarker, matching: find.text('09:02'));
        final dot = find.descendant(of: firstMarker, matching: find.byType(DecoratedBox));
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
        expect(tester.getBottomLeft(timeLabel).dy, lessThan(tester.getTopLeft(dot).dy));
        expect(tester.getCenter(dot).dx, closeTo(tester.getCenter(line(firstMarker)).dx, .1));
        expect(tester.getBottomLeft(dot).dy, closeTo(tester.getTopLeft(line(firstMarker)).dy, .1));
        expect(find.descendant(of: earlierMarker, matching: find.text('23:58')), findsOneWidget);
        expect(line(nextMarker), findsNothing);
        expect(line(earlierMarker), findsNothing);
        expect(_byKey('my-history-time-remote-2'), findsNothing);
        expect(find.text('Remote metadata work title'), findsWidgets);
        if (platform == TargetPlatform.windows) {
          List<InteractiveInkFeature> visibleInk(Finder cover) {
            final material = find.descendant(of: cover, matching: find.byType(Material));
            late final dynamic controller = Material.of(
              tester.element(find.descendant(of: material, matching: find.byType(AppEntryInkWell))),
            );
            return (controller.debugInkFeatures as List<InkFeature>? ?? [])
                .whereType<InteractiveInkFeature>()
                .where((feature) => feature.color.a > 0).toList();
          }

          await tester.pumpAndSettle();
          final colors = Theme.of(tester.element(card)).colorScheme;
          final bounds = tester.getRect(card);
          expect(visibleInk(card), isEmpty);
          final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(card));
          await tester.pumpAndSettle();
          expect(visibleInk(card).single.color, appHoverTint(colors));
          expect(tester.getRect(card), bounds);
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
          AudioDetail.empty(target).copyWith(workTitle: 'Edited actual work title'),
        );
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, 'Edited actual work title');
        await fixture.settings.setWorkNameDisplay(WorkNameDisplay.folderName);
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, PathDisplay.folderName(target.targetPath));
        expect(find.text('Remote metadata work title'), findsWidgets);
        await fixture.settings.setWorkNameDisplay(WorkNameDisplay.workTitle);
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, 'Edited actual work title');
        fixture.library.detailCacheService.markChanged(AudioDetail.empty(target));
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<Text>(title).data, PathDisplay.folderName(target.targetPath));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('report skeleton matches full card geometry on $platform', (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final wide = platform == TargetPlatform.windows;
      setTestViewport(tester, Size(wide ? 1080 : 360, 800));
      final pending = Completer<List<ListeningWorkDuration>>();
      await _pumpMyPage(
        tester,
        fixture,
        page: const MyListeningReportPage(),
        platform: platform,
        emptyActivity: true,
        overrides: [
          listeningDashboardServiceProvider.overrideWithValue(
            _reportActivity(pending.future),
          ),
        ],
      );
      await tester.pump();
      final cards = find.descendant(
        of: find.byType(MyListeningReportPage),
        matching: find.byType(Card),
      );
      expect(cards, findsNWidgets(9));
      for (final card in tester.widgetList<Card>(cards)) {
        expect(card.shape, isNull, reason: 'Report cards inherit CardTheme');
      }
      final before = [for (var i = 0; i < 9; i++) tester.getRect(cards.at(i))];
      expect(before[0].top == before[2].top, wide);
      expect(before[5].top == before[6].top, wide);
      for (var i = 0; i < before.length; i++) {
        expect(find.descendant(of: cards.at(i), matching: find.byType(ShimmerContainer)),
            findsWidgets);
      }
      expect(find.byType(ElementActionMenu), findsNothing);
      pending.complete([
        for (var i = 0; i < 10; i++)
          (
            entry: ListeningHistoryEntry(
              workKey: 'local:/album$i',
              track: testMusicTrack(
                path: '',
                name: 'Track $i',
                groupKey: '/album$i',
                groupTitle: 'Album $i',
              ).copyWith(remoteMetadata: {
                'voiceActors': ['Voice $i'],
                'circleName': 'Circle $i',
                'tags': ['Tag $i'],
              }),
            ),
            duration: Duration(minutes: 20 - i),
          ),
      ]);
      await pumpAndSettleWithAsync(tester);
      expect(find.byType(ShimmerContainer), findsNothing);
      expect(find.byType(ElementActionMenu), findsNWidgets(30));
      for (var i = 0; i < before.length; i++) {
        expect(tester.getRect(cards.at(i)), before[i], reason: 'Card $i');
      }
      for (var i = 5; i < 9; i++) {
        final card = cards.at(i);
        final bounds = tester.getRect(card);
        final rows = find.descendant(of: card, matching: find.byType(AppEntryInkWell));
        expect(rows, findsNWidgets(10));
        final header = find.descendant(of: card, matching: find.byType(Row)).first;
        const inset = AppControlMetrics.cardInsetPadding;
        expect(tester.getRect(rows.first).top - tester.getRect(header).bottom, inset.top);
        expect(bounds.bottom - tester.getRect(rows.last).bottom, inset.bottom);
        for (var j = 0; j < 10; j++) {
          final row = rows.at(j);
          final target = tester.getRect(row);
          expect(target.left - bounds.left, inset.left);
          expect(bounds.right - target.right, inset.right);
          expect(target.height, greaterThanOrEqualTo(AppControlMetrics.modalTileMinHeight(platform)));
          final bar = tester.getRect(find.descendant(
            of: row,
            matching: find.byType(LinearProgressIndicator),
          ));
          final line = tester.getRect(find.descendant(of: row, matching: find.byType(Row)).first);
          const padding = AppControlMetrics.cardContentPadding;
          expect(bar.left - target.left, padding.left);
          expect(target.right - bar.right, padding.right);
          expect(line.top - target.top, closeTo(target.bottom - bar.bottom, 0.01));
          expect(line.top - target.top, greaterThanOrEqualTo(padding.top));
        }
      }
    });

    testWidgets('report ranking context menus on $platform', (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final online = _HistoryOnline(createTestAsmrServices());
      addTearDown(fixture.dispose);
      addTearDown(online.dispose);
      final windows = platform == TargetPlatform.windows;
      setTestViewport(tester, Size(windows ? 1080 : 360, 800));
      final searches = <(String, bool)>[];
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await _pumpMyPage(
        tester,
        fixture,
        platform: platform,
        controller: online,
        emptyActivity: true,
        page: ElementSearchScope(
          open: (_, query, {required online}) async => searches.add((query, online)),
          child: const MyListeningReportPage(),
        ),
        overrides: [
          listeningDashboardServiceProvider.overrideWithValue(_reportActivity()),
        ],
      );
      await pumpAndSettleWithAsync(tester);

      for (final (label, kind, action) in [
        ('Report Voice', LibraryLikeElementKind.voiceActor, 'Search online'),
        ('Report Circle', LibraryLikeElementKind.circle, 'Search locally'),
        ('sleep', LibraryLikeElementKind.tag, 'Copy'),
      ]) {
        final row = find.text(label);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        final menu = tester.widget<ElementActionMenu>(
          find.ancestor(of: row, matching: find.byType(ElementActionMenu)),
        );
        expect(menu.kind, kind);
        if (windows) {
          await tester.tap(row, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        } else {
          await tester.longPress(row);
        }
        await tester.pumpAndSettle();
        for (final option in ['Search online', 'Search locally', 'Copy']) {
          expect(find.text(option), findsOneWidget);
        }
        await _tapAndWaitForAsync(tester, find.text(action));
        expect(find.byType(MyListeningReportPage), findsOneWidget);
      }
      expect(searches, [('Report Voice', true), ('Report Circle', false)]);
      expect(copied, 'sleep');
    });

    for (final (type, label, expected) in [
      (MyInterestType.voiceActors, 'Report Voice', 'Report Voice'),
      (MyInterestType.circles, 'Report Circle', 'Report Circle'),
      (MyInterestType.tags, 'sleep', 'Sleep'),
    ]) {
      testWidgets('report opens selected $type on $platform', (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final online = _HistoryOnline(createTestAsmrServices());
        addTearDown(fixture.dispose);
        addTearDown(online.dispose);
        setTestViewport(tester, Size(platform == TargetPlatform.windows ? 960 : 360, 800));
        final activity = _reportActivity();
        await _pumpMyPage(
          tester,
          fixture,
          platform: platform,
          controller: online,
          emptyActivity: true,
          overrides: [listeningDashboardServiceProvider.overrideWithValue(activity)],
        );
        await pumpAndSettleWithAsync(tester);
        final open = _byKey('my_open_listening_report');
        await tester.ensureVisible(open);
        await _tapAndWaitForAsync(tester, open);
        final row = find.text(label);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        final voice = type == MyInterestType.voiceActors;
        final avatar = find.descendant(
          of: find.ancestor(of: row, matching: find.byType(VoiceActorLabel)),
          matching: find.byType(ClipOval),
        );
        expect(avatar, voice ? findsOneWidget : findsNothing);
        await _tapAndWaitForAsync(tester, voice ? avatar : row);
        expect(find.byType(MyListeningReportPage), findsNothing);
        expect(find.byKey(PageStorageKey('my-section-${type.index + 1}')), findsOneWidget);
        final chips = tester.widgetList<AppElementChip>(find.byType(AppElementChip));
        expect(chips.singleWhere((chip) => chip.selected).label, expected);
        if (voice) {
          final labels = find.byWidgetPredicate(
            (widget) => widget is VoiceActorLabel && widget.name == expected,
          );
          expect(labels, findsNWidgets(2));
          expect(find.descendant(of: labels, matching: find.text(expected)), findsNWidgets(2));
          expect(find.text("${fixture.languageProvider.tr('my_related')} · "), findsOneWidget);
        } else {
          expect(find.text('${fixture.languageProvider.tr('my_related')} · $expected'), findsOneWidget);
        }
      });
    }

    testWidgets('Listening report uses header categories on $platform', (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final width = platform == TargetPlatform.windows ? 960.0 : 360.0;
      setTestViewport(tester, Size(width, 800));
      await _pumpMyPage(tester, fixture, platform: platform, emptyActivity: true);
      await pumpAndSettleWithAsync(tester);
      final open = _byKey('my_open_listening_report');
      await tester.ensureVisible(open);
      await tester.tap(open);
      await pumpAndSettleWithAsync(tester);
      final title = find.text(fixture.languageProvider.tr('my_report_title'));
      final selector = _byKey('listening_report_range_selector');
      final icon = find.descendant(
        of: find.byType(HeaderTopCapsule),
        matching: find.byIcon(Icons.insights_rounded),
      );
      expect(tester.getCenter(icon).dx, lessThan(tester.getRect(title).left));
      expect(tester.getTopLeft(selector).dy, greaterThan(tester.getBottomLeft(title).dy));
      final week = find.text(fixture.languageProvider.tr('my_report_range_7d'));
      final segment = find.ancestor(of: week, matching: find.byType(InkWell)).first;
      expect(tester.getCenter(segment).dx, closeTo(tester.getCenter(week).dx, 0.5));
      expect(tester.getCenter(segment).dy, closeTo(tester.getCenter(week).dy, 0.5));
      await tester.tap(week);
      await pumpAndSettleWithAsync(tester);
      final indicator = tester.getRect(_byKey('header_category_indicator'));
      expect(indicator.contains(tester.getCenter(week)), isTrue);
      await tester.tap(find.byType(AppHeaderBackButton));
      await pumpAndSettleWithAsync(tester);
      expect(open, findsOneWidget);
    });

    testWidgets('My page empty state and interval interaction on $platform', (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      setTestViewport(tester, const Size(960, 800));
      await _pumpMyPage(tester, fixture, platform: platform, emptyActivity: true);
      await pumpAndSettleWithAsync(tester);
      final i18n = fixture.languageProvider;
      expect(find.text(i18n.tr('my_listening_time')), findsOneWidget);

      expect(find.text(i18n.tr('my_no_history')), findsNothing);
      expect(_byKey('my-banner-placeholder'), findsOneWidget);
      final shortcut = _byKey('my_collections_button');
      final chart = find.text(i18n.tr('my_listening_time'));
      expect(
        tester.getCenter(shortcut).dy,
        greaterThan(tester.getCenter(find.text(i18n.tr('my_random'))).dy),
      );
      final random = find.text(i18n.tr('my_random'));
      expect(tester.getCenter(chart).dx, greaterThan(tester.getCenter(random).dx));
      final left = tester.getRect(find.ancestor(of: random, matching: find.byType(Card)));
      final right = tester.getRect(find.ancestor(of: chart, matching: find.byType(Card)));
      expect(left.top, closeTo(right.top, .1));
      expect(left.bottom, closeTo(right.bottom, .1));
      void expectEqualTitleTopAndLeft(Finder titleFinder) {
        final titleRect = tester.getRect(titleFinder);
        final cardRect = tester.getRect(
          find.ancestor(of: titleFinder, matching: find.byType(Card)).first,
        );
        expect(
          titleRect.top - cardRect.top,
          closeTo(titleRect.left - cardRect.left, 0.1),
        );
      }

      expectEqualTitleTopAndLeft(random);
      expectEqualTitleTopAndLeft(chart);
      expect(tester.getCenter(shortcut).dy, greaterThan(right.bottom));
      await tester.ensureVisible(chart);
      await tester.pumpAndSettle();
      final interestsHeading = find.text(i18n.tr('my_interests'));
      expect(
        tester.getCenter(interestsHeading).dy,
        greaterThan(tester.getCenter(chart).dy),
      );
      expectEqualTitleTopAndLeft(interestsHeading);
      for (final type in MyInterestType.values) {
        expectEqualTitleTopAndLeft(find.text(i18n.tr(type.titleKey)));
      }
      final heading = find.text(i18n.tr('my_listening_time'));
      await tester.ensureVisible(heading);
      final headingBounds = tester.getRect(heading);
      final durationBounds = tester.getRect(_byKey('listening-duration'));
      final styles = tester.getRect(_byKey('listening-style-bar'));
      final date = tester.getRect(_byKey('listening-date-selector'));
      expect(date.top, closeTo(styles.bottom, 1));
      expect(durationBounds.top, greaterThan(headingBounds.bottom));
      expect(durationBounds.left, closeTo(headingBounds.left, .1));
      expect(
        tester.getTopLeft(_byKey('listening-chart-intervals')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(_byKey('listening-chart-bars')).dy),
      );
      final intervals = find.descendant(
        of: _byKey('listening-chart-intervals'),
        matching: find.byType(ChoiceChip),
      );
      expect(intervals, findsNWidgets(4));
      for (var i = 1; i < 4; i++) {
        expect(
          tester.getRect(intervals.at(i)).left -
              tester.getRect(intervals.at(i - 1)).right,
          closeTo(8, 0.01),
        );
      }
      await tester.ensureVisible(find.text(i18n.tr('my_interval_year')));
      await tester.tap(find.text(i18n.tr('my_interval_year')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(
              find.ancestor(
                of: find.text(i18n.tr('my_interval_year')),
                matching: find.byType(ChoiceChip),
              ),
            ).selected,
        isTrue,
      );

      await _tapAndWaitForAsync(tester, find.byTooltip(i18n.tr('my_history')));
      expect(find.byType(MyHistoryPage), findsOneWidget);
      expect(find.byType(HeaderSegmentedCategoryBar<int>), findsOneWidget);
      expect(
        tester.widget<HeaderTopCapsule>(find.byType(HeaderTopCapsule)).title,
        i18n.tr('my_history'),
      );
      await _tapAndWaitForAsync(tester, find.byType(AppHeaderBackButton));
      await tester.ensureVisible(_byKey('my-shortcut-marked'));
      await _tapAndWaitForAsync(tester, find.text(i18n.tr('my_tags')));
      expect(find.text(i18n.tr('my_no_interests')), findsOneWidget);
      expect(find.text(i18n.tr('my_related')), findsNothing);
      expect(find.text(i18n.tr('my_no_works')), findsNothing);
      expectEqualTitleTopAndLeft(find.text(i18n.tr('my_interests')));
      await _tapAndWaitForAsync(tester, find.text(i18n.tr('my_add_interest')));
      expect(find.byType(MyTagManagementPage), findsOneWidget);
      await tester.pageBack();
      await pumpAndSettleWithAsync(tester);
      await _tapAndWaitForAsync(tester, find.text(i18n.tr('work_status_all')));
      await _tapAndWaitForAsync(tester, _byKey('my-shortcut-marked'));
      expect(_byKey('my-filter-marked'), findsOneWidget);
      expect(_byKey('my-filter-all'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'recommendation loading skeleton matches banner cover aspect ratio and compact layout',
    (tester) async {
      final pending = Completer<List<AsmrWork>>();
      final controller = _PendingRecommendationController(createTestAsmrServices(), pending);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete(const []);
        controller.dispose();
        fixture.dispose();
      });
      final active = ValueNotifier<int>(3);
      addTearDown(active.dispose);

      final track = testMusicTrack(
        path: '/library/compact/track.mp3',
        name: 'Track',
        groupKey: '/library/compact',
        groupTitle: 'Compact',
      );
      fixture.library.addWatchedFolder(track.groupKey, notify: false);
      fixture.library.addTracks([track], persist: false);
      await tester.runAsync(fixture.library.ensureCardSnapshot);
      setTestViewport(tester, const Size(320, 640));
      await _pumpMyPage(
        tester,
        fixture,
        page: MyPage(tabIndex: 3, activeTabIndexListenable: active),
        controller: controller,
        emptyActivity: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final placeholder = _byKey('my-banner-placeholder');
      final cover = _byKey('my-banner-skeleton-cover');
      final progress = _byKey('my-banner-skeleton-progress');
      expect(placeholder, findsOneWidget);
      expect(cover, findsOneWidget);
      expect(progress, findsOneWidget);
      final coverSize = tester.getSize(cover);
      expect(coverSize.width / coverSize.height, closeTo(kStandardCoverAspectRatio, 0.05));
      final progressRect = tester.getRect(progress);
      expect(progressRect.height, closeTo(12.0, 0.01));
      final trackRect = tester.getRect(_byKey('my-banner-skeleton-progress-track'));
      final thumbRect = tester.getRect(_byKey('my-banner-skeleton-progress-thumb'));
      expect(trackRect.left, closeTo(progressRect.left, 0.01));
      expect(trackRect.right, closeTo(progressRect.right, 0.01));
      expect(thumbRect.center.dx, closeTo(progressRect.left, 0.01));
      // No stray shimmer bars or pills appear below the progress bar; only the
      // control icon silhouettes occupy the row underneath it.
      final coverRect = tester.getRect(cover);
      final shimmers = find.descendant(of: placeholder, matching: find.byType(ShimmerContainer));
      for (final element in shimmers.evaluate()) {
        final rect = tester.getRect(find.byElementPredicate((e) => e == element));
        if ((rect.left - coverRect.left).abs() < 1 &&
            (rect.width - coverRect.width).abs() < 1) {
          continue;
        }
        expect(rect.bottom, lessThanOrEqualTo(progressRect.bottom + 0.01));
      }
      for (final icon in const [
        Icons.skip_previous_rounded,
        Icons.play_circle_fill_rounded,
        Icons.skip_next_rounded,
        Icons.star_border_rounded,
      ]) {
        final iconFinder = find.descendant(of: placeholder, matching: find.byIcon(icon));
        expect(iconFinder, findsOneWidget);
        expect(tester.getRect(iconFinder).top, greaterThan(progressRect.bottom));
      }
      final playlistIconFinder = find.descendant(
        of: placeholder,
        matching: find.byType(PlaylistIcon),
      );
      expect(playlistIconFinder, findsOneWidget);
      expect(tester.widget<PlaylistIcon>(playlistIconFinder).variant, PlaylistIconVariant.add);
      expect(tester.getRect(playlistIconFinder).top, greaterThan(progressRect.bottom));
      final icons = [
        for (final icon in [
          Icons.skip_previous_rounded,
          Icons.play_circle_fill_rounded,
          Icons.skip_next_rounded,
          Icons.not_interested_rounded,
        ])
          find.descendant(of: placeholder, matching: find.byIcon(icon)),
        playlistIconFinder,
        find.descendant(of: placeholder, matching: find.byIcon(Icons.star_border_rounded)),
      ].map(tester.getRect).toList();
      for (final (index, rect) in icons.indexed) {
        final size = index < 3 ? 32.0 : 24.0;
        expect(rect.width, closeTo(size, 0.01));
        expect(rect.height, closeTo(size, 0.01));
        expect(rect.center.dy, closeTo(icons.first.center.dy, 0.01));
      }
      final step = icons[1].center.dx - icons[0].center.dx;
      for (final i in [2, 4, 5]) {
        expect(icons[i].center.dx - icons[i - 1].center.dx, closeTo(step, 0.01));
      }
      expect(icons[3].center.dx - icons[2].center.dx, greaterThan(step));
      expect(tester.getRect(placeholder).bottom, greaterThan(coverRect.bottom));
      expect(find.descendant(of: placeholder, matching: find.byType(Slider)), findsNothing);
      expect(find.descendant(of: placeholder, matching: find.byType(IconButton)), findsNothing);

      pending.complete(const []);
      await pumpAndSettleWithAsync(tester);
      final play = find.widgetWithIcon(IconButton, Icons.play_circle_fill_rounded);
      final skip = find.widgetWithIcon(IconButton, Icons.not_interested_rounded);
      final windows = Theme.of(tester.element(play)).platform == TargetPlatform.windows;
      expect(tester.getSize(play), Size.square(windows ? 42 : 40));
      expect(tester.getSize(skip), const Size.square(36));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'recommendation loading skeleton places controls beside cover in wide desktop layout and matches loaded card geometry',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final pending = Completer<List<AsmrWork>>();
      final controller = _PendingRecommendationController(createTestAsmrServices(), pending);
      final fixture = AppRuntimeWidgetTestFixture();
      final active = ValueNotifier<int>(3);
      addTearDown(() {
        if (!pending.isCompleted) pending.complete(const []);
        active.dispose();
        controller.dispose();
        fixture.dispose();
        debugDefaultTargetPlatformOverride = null;
      });
      final track = testMusicTrack(
        path: '/library/RJ123456/01_track.mp3',
        groupKey: '/library/RJ123456',
        groupTitle: 'RJ123456',
        name: '01_track',
      );
      fixture.library.addWatchedFolder(track.groupKey, notify: false);
      fixture.library.addTracks([track], persist: false);
      await tester.runAsync(fixture.library.ensureCardSnapshot);

      setTestViewport(tester, const Size(1100, 640));
      await _pumpMyPage(
        tester,
        fixture,
        page: MyPage(tabIndex: 3, activeTabIndexListenable: active),
        controller: controller,
        emptyActivity: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final placeholder = _byKey('my-banner-placeholder');
      final cover = _byKey('my-banner-skeleton-cover');
      final progress = _byKey('my-banner-skeleton-progress');
      final skeletonCard = find.ancestor(of: placeholder, matching: find.byType(Card)).first;
      final skeletonCardRect = tester.getRect(skeletonCard);
      final coverRect = tester.getRect(cover);
      final progressRect = tester.getRect(progress);

      expect(progressRect.height, closeTo(12.0, 0.01));
      final trackRect = tester.getRect(_byKey('my-banner-skeleton-progress-track'));
      final thumbRect = tester.getRect(_byKey('my-banner-skeleton-progress-thumb'));
      expect(trackRect.left, closeTo(progressRect.left, 0.01));
      expect(trackRect.right, closeTo(progressRect.right, 0.01));
      expect(thumbRect.center.dx, closeTo(progressRect.left, 0.01));
      final starFinder = find.descendant(
        of: placeholder,
        matching: find.byIcon(Icons.star_border_rounded),
      );
      final playlistFinder = find.descendant(of: placeholder, matching: find.byType(PlaylistIcon));
      expect(starFinder, findsOneWidget);
      expect(playlistFinder, findsOneWidget);
      expect(tester.widget<PlaylistIcon>(playlistFinder).variant, PlaylistIconVariant.add);
      // In wide layout (>= 440), controls sit in the left column beside cover.
      expect(tester.getRect(starFinder).right, lessThan(coverRect.left));
      expect(tester.getRect(starFinder).top, greaterThan(progressRect.bottom));
      expect(tester.getRect(playlistFinder).right, lessThan(coverRect.left));
      expect(tester.getRect(playlistFinder).top, greaterThan(progressRect.bottom));

      pending.complete(const []);
      await pumpAndSettleWithAsync(tester);

      final loadedCard = find.ancestor(of: find.byType(Slider), matching: find.byType(Card)).first;
      expect(tester.getRect(loadedCard).height, closeTo(skeletonCardRect.height, 0.5));

      // Header places mode selector and previous pick inline to the right of title.
      final titleRect = tester.getRect(find.text(fixture.languageProvider.tr('my_random')));
      final modeRect = tester.getRect(_byKey('my-recommendation-mode-button'));
      final prevPickRect = tester.getRect(_byKey('my-recommendation-previous-button'));
      expect(modeRect.left, greaterThan(titleRect.right));
      expect(modeRect.center.dy, closeTo(titleRect.center.dy, 4.0));
      expect(prevPickRect.left, greaterThan(modeRect.right));
      expect(prevPickRect.center.dy, closeTo(titleRect.center.dy, 4.0));

      // Skip ("not interested") sits immediately to the left of add-to-playlist on the controls row.
      final skipRect = tester.getRect(find.byIcon(Icons.not_interested_rounded));
      final addRect = tester.getRect(
        find.descendant(of: loadedCard, matching: find.byType(PlaylistIcon)),
      );
      final playButton = find.widgetWithIcon(
        IconButton,
        Icons.play_circle_fill_rounded,
      );
      final skipButton = find.widgetWithIcon(
        IconButton,
        Icons.not_interested_rounded,
      );
      expect(tester.getSize(playButton), const Size.square(42));
      expect(tester.getSize(skipButton), const Size.square(36));
      expect(skipRect.width, closeTo(24, 0.01));
      expect(addRect.width, closeTo(24, 0.01));
      expect(skipRect.right, lessThanOrEqualTo(addRect.left));
      expect(skipRect.center.dy, closeTo(addRect.center.dy, 2.0));
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'listening overview stacks 4 stats vertically to the left of the chart plot without overflow',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final repository = _ListeningRepository()
        ..days = [
          ListeningDay(
            date: DateTime.now(),
            duration: const Duration(hours: 2, minutes: 30),
          ),
          ListeningDay(
            date: DateTime.now().subtract(const Duration(days: 1)),
            duration: const Duration(hours: 1, minutes: 15),
          ),
        ];
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => const [],
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final active = ValueNotifier<int>(3);
      addTearDown(() {
        active.dispose();
        activity.dispose();
        fixture.dispose();
      });

      setTestViewport(tester, const Size(1100, 700));
      await _pumpMyPage(
        tester,
        fixture,
        page: MyPage(tabIndex: 3, activeTabIndexListenable: active),
        overrides: [
          listeningActivityServiceProvider.overrideWithValue(activity),
          listeningOtherDeviceShareProvider.overrideWith((_) async => 0.42),
        ],
      );
      await pumpAndSettleWithAsync(tester);

      final overviewRect = tester.getRect(_byKey('listening-overview'));
      final barsRect = tester.getRect(_byKey('listening-chart-bars'));
      final durationRect = tester.getRect(_byKey('listening-duration'));
      final intervalsRect = tester.getRect(_byKey('listening-chart-intervals'));

      expect(overviewRect.right, lessThan(barsRect.left));
      expect(overviewRect.top, greaterThanOrEqualTo(durationRect.bottom - 1));
      expect(overviewRect.bottom, lessThanOrEqualTo(intervalsRect.top + 1));

      const statKeys = [
        'my_time_total',
        'my_time_month',
        'my_streak_days',
        'my_other_devices',
      ];
      final rects = [
        for (final key in statKeys)
          tester.getRect(_byKey('listening-overview-$key')),
      ];
      for (var i = 1; i < rects.length; i++) {
        expect(rects[i].left, closeTo(rects[0].left, 0.5));
        expect(rects[i].top, greaterThan(rects[i - 1].bottom));
      }

      // Narrow phone with large text scale also stays overflow-free.
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(() {
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      await pumpAndSettleWithAsync(tester);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );
}

class _PendingRecommendationController extends _InterestController {
  _PendingRecommendationController(super.services, this.pending);

  final Completer<List<AsmrWork>> pending;

  @override
  Future<List<AsmrWork>> personalRecommendations(
    String query,
    int seed,
    AsmrRequestCancellationToken cancellation,
  ) => pending.future;
}

ListeningActivityService _reportActivity([
  Future<List<ListeningWorkDuration>>? pending,
]) => ListeningActivityService(
  repository: _ListeningRepository(),
  detailsRepository: _ReportDetails(pending),
  readUsage: () async => [],
  acknowledgeUsage: (_) async {},
  resolveTrack: (_) => null,
  recordInterests: ({required batchId, required contributions}) async {},
);

class _ReportDetails extends Fake implements ListeningActivityDetailsRepository {
  _ReportDetails(this.pending);
  final Future<List<ListeningWorkDuration>>? pending;

  @override
  Future<List<ListeningWorkDuration>> loadWorkDurationsInRange({
    DateTime? start,
    DateTime? endExclusive,
  }) async => pending ?? [
    for (final code in ['RJ123456', 'RJ234567', 'RJ345678'])
      (
        entry: ListeningHistoryEntry(
          workKey: 'rj:$code',
          track: testMusicTrack(
            path: '',
            name: code,
            groupKey: 'rj:$code',
            groupTitle: code,
          ).copyWith(remoteMetadata: {
            'voiceActors': ['Report Voice'],
            'circleName': 'Report Circle',
            'tags': ['sleep'],
          }),
        ),
        duration: const Duration(minutes: 10),
      ),
  ];
}

class _ReportRemote extends RemoteLibraryController {
  _ReportRemote({required super.syncService});

  final works = [
    for (final code in ['RJ123456', 'RJ234567'])
      RemoteLibraryWork(
        sourceId: 'nas',
        workId: code,
        rjCode: code,
        title: 'Remote $code',
        circleName: '',
      ),
  ];

  @override
  Future<void> initialize() async {}

  @override
  RemoteLibraryWork? resolveHistoryWork(MusicTrack track, String? rjCode) =>
      works.where((work) => work.rjCode == rjCode).firstOrNull;

  @override
  RemoteLibraryWork? workByUniqueKey(String uniqueKey) =>
      works.where((work) => work.uniqueKey == uniqueKey).firstOrNull;
}

class _HistoryOnline extends _InterestController {
  _HistoryOnline(super.services);

  final codes = <String>[];

  @override
  Future<List<AsmrTrackFile>> ensureTrackTree(
    AsmrWork work, {
    bool forceRefresh = false,
  }) async => const [];

  @override
  Future<AsmrWorkInfo> fetchWorkInfo(int workId) async => (
    work: AsmrWork.fromJson({'id': workId}),
    editions: const <AsmrWorkEdition>[],
  );

  @override
  Future<void> initializeForVisiblePage({
    AsmrContentLanguage? defaultLanguage,
  }) async {}

  @override
  Future<AsmrWork?> findWorkByRjCode(String rjCode) async {
    codes.add(rjCode);
    return AsmrWork.fromJson({
      'id': int.parse(rjCode.substring(2)),
      'sourceId': rjCode,
      'title': 'Online $rjCode',
      'circleName': 'Circle',
      'voiceActors': const ['Voice'],
      'tags': const ['Tag'],
    });
  }
}

class _InterestController extends AsmrLibraryController {
  @override
  Future<List<AsmrWork>> personalRecommendations(
    String query,
    int seed,
    AsmrRequestCancellationToken cancellation,
  ) async {
    if (query.isEmpty) recommendationReads++;
    return picks;
  }

  int recommendationReads = 0;
  List<AsmrWork> picks = const [];
  List<AsmrWork> reviewed = const [];
  @override
  List<AsmrWork> get reviewedWorks => reviewed;
  @override
  Future<List<MusicTrack>> loadPlayableTracks(AsmrWork work) async => [
    for (final name in ['A', 'B'])
      testMusicTrack(
        name: 'Track $name',
        path: 'https://example.com/${work.id}/$name.mp3',
        groupKey: work.workKey,
        groupTitle: work.title,
      ),
  ];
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
    return voices.fillInterestSlots(voices.rankedListeningInterests);
  }

  @override
  List<AsmrTagInterest> get listenedVoiceActorInterests => voices.listenedInterests;
  @override
  Set<String> get manualInterestVoiceActorKeys => voices.manualInterests;
  @override
  Set<String> get excludedVoiceActorKeys => voices.excluded;
  @override
  List<AsmrTagInterest> get circleInterests =>
      circles.fillInterestSlots(circles.rankedListeningInterests);
  @override
  List<AsmrTagInterest> get listenedCircleInterests => circles.listenedInterests;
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
  Future<void> ensureTagInterests({List<MusicTrack>? localTracks}) => ready.future;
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
  Future<List<ListeningHistoryEntry>> loadHistory({
    HistoryRange? range,
    ListeningHistoryEntry? after,
    int limit = 40,
  }) async {
    historyReads++;
    return history
        .where(
          (e) =>
              range == null ||
              (e.lastPlayedAt != null &&
                  !e.lastPlayedAt!.isBefore(range.start) &&
                  e.lastPlayedAt!.isBefore(range.endExclusive)),
        ).skip(after == null ? 0 : history.indexOf(after) + 1).take(limit).toList();
  }

  @override
  Future<ListeningHistoryEntry?> removeHistoryEntry(String workKey) async {
    final removed = history.where((entry) => entry.workKey == workKey).firstOrNull;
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
