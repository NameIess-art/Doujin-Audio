import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'dart:async';

import 'package:doujin_audio/core/app_language.dart';
import 'package:doujin_audio/core/immutable_collections.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/sliver_masonry_grid.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_remote_catalog_service.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_tab.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'support/test_playback_commands.dart';

void main() {
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(interaction.resetForTest);

  testWidgets(
    'online cards request thumbnails while detail artwork keeps full size',
    (tester) async {
      final works = [
        AsmrWork.fromJson(const {
          'id': 1,
          'title': 'Thumbnail available',
          'thumbnailUrl': 'https://cover/thumbnail',
          'coverUrl': 'https://cover/normal',
          'mainCoverUrl': 'https://cover/main',
        }),
        AsmrWork.fromJson(const {
          'id': 2,
          'title': 'Main cover only',
          'thumbnailUrl': ' ',
          'mainCoverUrl': 'https://cover/main-only',
        }),
        AsmrWork.fromJson(const {
          'id': 3,
          'title': 'Normal cover only',
          'coverUrl': 'https://cover/normal-only',
        }),
      ];
      final controller = _PresentationController(createTestAsmrServices())
        ..publishedWorks = works;
      final service = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: service,
        remoteCoverDownloader: (_) async => null,
      );
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
      );
      addTearDown(service.dispose);
      addTearDown(controller.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await pumpUntilFound(tester, find.byType(AsyncRemoteCoverImage));
      expect(
        tester
            .widgetList<AsyncRemoteCoverImage>(
              find.byType(AsyncRemoteCoverImage),
            )
            .map((cover) => cover.url),
        [
          'https://cover/thumbnail',
          'https://cover/main-only',
          'https://cover/normal-only',
        ],
      );
      expect(works.first.preferredCoverUrl, 'https://cover/main');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'online favorites load a DLsite cover when ASMR.ONE covers are unavailable',
    (tester) async {
      const thumbnail = 'https://api.asmr-300.com/api/cover/7.jpg?type=240x240';
      const main = 'https://api.asmr-300.com/api/cover/7.jpg?type=main';
      const dlsite =
          'https://img.dlsite.jp/modpub/images2/work/doujin/'
          'RJ001000/RJ000007_img_main.jpg';
      final requested = <String>[];
      final service = LibraryService();
      final cache = CoverArtworkCacheService(
        libraryService: service,
        remoteCoverDownloader: (url) async {
          requested.add(url);
          return url == dlsite ? 'assets/icons/app_mark_light.png' : null;
        },
      );
      final controller = _PresentationController(createTestAsmrServices());
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
      );
      addTearDown(service.dispose);
      addTearDown(controller.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await pumpUntilFound(tester, find.text('Published work'));

      controller.publishedWorks = [
        AsmrWork.fromJson(const {
          'id': 7,
          'source_id': 'RJ000007',
          'source_type': 'DLSITE',
          'title': 'Stored favorite',
          'isFavorite': true,
        }),
      ];
      tester
          .widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
            find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
          )
          .onSelected(AsmrCategoryType.favorites);

      final favoriteCover = find.descendant(
        of: find.byKey(const PageStorageKey(AsmrCategoryType.favorites)),
        matching: find.byType(RetryingFileImage),
      );
      await pumpUntilFound(tester, favoriteCover);
      final decodedImage = find.descendant(
        of: favoriteCover,
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        ),
      );
      await pumpUntilFound(tester, decodedImage);
      expect(requested, [
        thumbnail,
        main,
        'https://api.asmr-200.com/api/cover/7.jpg?type=240x240',
        'https://api.asmr-200.com/api/cover/7.jpg?type=main',
        dlsite,
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final mode in WorkLibraryDisplayMode.values) {
    testWidgets(
      'online work metadata uses platform gestures before ${mode.name} card selection',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = [
            AsmrWork.fromJson(const {
              'id': 1,
              'title': 'Work with two tags',
              'tags': ['First', 'Second'],
            }),
            AsmrWork.fromJson(const {
              'id': 2,
              'title': 'Japanese catalog work',
              'sourceType': 'jp-asmr',
            }),
          ];
        final fixture = AppRuntimeWidgetTestFixture(
          configureSettingsRepository: (settings) {
            settings.workLibraryDisplayMode = mode;
            settings.syncSlice(isInitialized: true);
          },
        );
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        final copied = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add(call.arguments['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final title = find.text('Work with two tags');
        await pumpUntilFound(tester, title);
        await tester.pumpAndSettle();
        final card = find.ancestor(
          of: title,
          matching: find.byType(UnifiedContextMenuRegion),
        );
        expect(
          find.descendant(of: card, matching: find.text('ASMR.ONE')),
          findsOneWidget,
        );
        final japaneseCard = find.ancestor(
          of: find.text('Japanese catalog work'),
          matching: find.byType(UnifiedContextMenuRegion),
        );
        expect(
          find.descendant(of: japaneseCard, matching: find.text('JP ASMR')),
          findsOneWidget,
        );
        bool cardActionsEnabled() =>
            tester.widget<UnifiedContextMenuRegion>(card).enabled;
        final isWindows = defaultTargetPlatform == TargetPlatform.windows;
        final pointer = isWindows
            ? PointerDeviceKind.mouse
            : PointerDeviceKind.touch;

        Future<void> hold(Finder target, {required bool expectRipple}) async {
          final dynamic ink = Material.of(tester.element(target));
          final gesture = await tester.startGesture(
            tester.getCenter(target),
            kind: pointer,
          );
          await tester.pump(const Duration(milliseconds: 200));
          final features = ink.debugInkFeatures as List<InkFeature>?;
          final hasRipple =
              features?.whereType<InteractiveInkFeature>().any(
                (feature) => feature is! InkHighlight && feature is! NoSplash,
              ) ??
              false;
          expect(hasRipple, expectRipple);
          await tester.pump(kLongPressTimeout);
          await gesture.up();
        }

        if (isWindows) {
          await tester.tap(find.text('#First'), kind: pointer);
          final detail = find.byType(WorkDetailPage);
          await pumpUntilFound(tester, detail);
          expect(find.text('Search locally'), findsNothing);
          Navigator.of(tester.element(detail)).pop();
          await pumpUntilNotFound(tester, detail);
          await tester.pumpAndSettle();
        }

        for (final tag in ['First', 'Second']) {
          final element = find.text('#$tag');
          if (isWindows && tag == 'Second') {
            final rightClick = await tester.startGesture(
              tester.getCenter(element),
              kind: pointer,
              buttons: kSecondaryMouseButton,
            );
            await tester.pump(kPressTimeout + const Duration(milliseconds: 50));
            await rightClick.up();
          } else if (isWindows) {
            await tester.tap(
              element,
              kind: pointer,
              buttons: kSecondaryMouseButton,
            );
          } else {
            await hold(element, expectRipple: false);
          }
          await tester.pumpAndSettle();

          expect(find.text('Search online'), findsOneWidget);
          expect(find.text('Search locally'), findsOneWidget);
          expect(
            find.text(fixture.languageProvider.tr('select_multiple')),
            findsNothing,
          );
          expect(cardActionsEnabled(), isTrue);
          await tester.tap(find.text('Copy'));
          await tester.pumpAndSettle();
        }
        expect(copied, ['First', 'Second']);

        final selectionTarget = isWindows
            ? find.text('#Second')
            : mode == WorkLibraryDisplayMode.list
            ? find.descendant(
                of: card,
                matching: find.byIcon(Icons.local_offer_rounded),
              )
            : title;
        await hold(selectionTarget, expectRipple: !isWindows);
        await tester.pumpAndSettle();

        expect(find.text('Search locally'), findsNothing);
        expect(cardActionsEnabled(), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  Widget pageStack(ValueNotifier<int> activeTab) =>
      AppFadeThroughIndexedStack.lazy(
        indexListenable: activeTab,
        duration: Duration.zero,
        itemCount: 2,
        itemBuilder: (_, i) => [
          AsmrTab(activeTabIndexListenable: activeTab),
          const SizedBox.shrink(),
        ][i],
      );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('online pagination ignores scrolling away from the footer on $platform', (
      tester,
    ) async {
      final controller = _PresentationController(createTestAsmrServices())
        ..workCount = 100
        ..hasMore = true;
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(controller.dispose);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await pumpUntilFound(tester, find.text('Published work'));
      final context = tester.element(find.byType(CustomScrollView).first);
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 2000,
        pixels: 1600,
        viewportDimension: 500,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      void sendUpdate(double delta) => ScrollUpdateNotification(
        metrics: metrics,
        context: context,
        scrollDelta: delta,
      ).dispatch(context);

      sendUpdate(-20);
      await tester.pump();
      expect(controller.loadMoreCount, 0);
      sendUpdate(20);
      await tester.pump();
      expect(controller.loadMoreCount, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant({platform}));

    testWidgets(
      'online pagination status retains mounted cards on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = immutableList([
            for (var index = 0; index < 1000; index++)
              AsmrWork.fromJson({'id': index + 1, 'title': 'Work $index'}),
          ])
          ..hasMore = true
          ..paginationToken = Object();
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final cards = find.byType(LibraryLikeMetadataWorkCardContent);
        await pumpUntilFound(tester, cards);
        await tester.pumpAndSettle();
        final mountedCards = cards.evaluate().toSet();
        var cardBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (mountedCards.contains(element)) cardBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);

        await controller.loadMoreCategory(AsmrCategoryType.collected);
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(controller.hasMore, isFalse);
        expect(cardBuilds, 0);
        expect(cards.evaluate().toSet(), mountedCards);

        controller
          ..appendedTo = (token: controller.paginationToken!, length: 1000)
          ..paginationToken = Object()
          ..publishedWorks = [
            ...controller.publishedWorks!,
            AsmrWork.fromJson(const {'id': 1001, 'title': 'Appended work'}),
          ]
          ..publish('Appended page');
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(
          cardBuilds,
          0,
          reason: 'Appending a page must preserve unchanged card contents',
        );
        expect(cards.evaluate().toSet(), mountedCards);

        // Data commits still update the same mounted rows.
        controller
          ..publishedWorks = [
            AsmrWork.fromJson(const {'id': 1, 'title': 'Updated work'}),
            ...controller.publishedWorks!.skip(1),
          ]
          ..publish('Updated work');
        await pumpUntilFound(tester, find.text('Updated work'));
        expect(cardBuilds, greaterThan(0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'online pagination preserves grid layout for source updates on $platform',
      (tester) async {
        final firstPage = AsmrWorkSnapshot([
          for (var id = 1; id <= 1000; id++)
            AsmrWork.fromJson({'id': id, 'title': 'Work $id'}),
        ]);
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = firstPage
          ..paginationToken = Object();
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              workLibraryDisplayModeProvider.overrideWithValue(
                WorkLibraryDisplayMode.grid,
              ),
            ],
          ),
        );
        final cards = find.byType(LibraryLikeMetadataWorkCardContent);
        await pumpUntilFound(tester, cards);
        await tester.pumpAndSettle();
        final mountedCards = cards.evaluate().toSet();
        final grid = find.byType(SliverMasonryGrid).first;
        final layoutKey = tester.widget<SliverMasonryGrid>(grid).layoutKey;
        final rebuilt = <Element>{};
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (mountedCards.contains(element)) rebuilt.add(element);
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);

        final changed = firstPage.first.mergeResources(const [
          AsmrWorkResource(
            source: AsmrCatalogSource.japaneseAsmr,
            id: 1,
            code: '',
            pageUrl: '',
          ),
        ]);
        controller
          ..appendedTo = (
            token: controller.paginationToken!,
            length: firstPage.length,
          )
          ..paginationToken = Object()
          ..publishedWorks = firstPage.updated(
            additions: [
              AsmrWork.fromJson(const {'id': 1001, 'title': 'Second page'}),
            ],
            replacements: {0: changed},
          )
          ..publish('Second page');
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(rebuilt.single.widget, isA<LibraryLikeMetadataWorkCardContent>());
        expect(cards.evaluate().toSet(), mountedCards);
        expect(tester.widget<SliverMasonryGrid>(grid).layoutKey, layoutKey);

        final updated = AsmrWorkSnapshot(controller.publishedWorks!);
        controller
          ..appendedTo = (
            token: controller.paginationToken!,
            length: updated.length,
          )
          ..paginationToken = Object()
          ..publishedWorks = updated.updated(
            replacements: {
              0: AsmrWork.fromJson({
                ...changed.toJson(),
                'title': 'Updated work title',
              }),
            },
          )
          ..publish('Changed metadata');
        await pumpUntilFound(tester, find.text('Updated work title'));
        expect(tester.widget<SliverMasonryGrid>(grid).layoutKey, isNot(layoutKey));
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'online library retains separate cards for equal source IDs on $platform',
      (tester) async {
        final one = AsmrWork.fromJson(const {
          'id': 7,
          'title': 'ASMR ONE work',
        });
        final japanese = AsmrWork.fromJson(const {
          'id': 7,
          'title': 'Japanese work',
          'resources': [
            {
              'source': 'japaneseAsmr',
              'id': 7,
              'code': '',
              'pageUrl': 'https://example.invalid/work/7',
            },
          ],
        });
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = [one, japanese]
          ..combinedTotalCount = 123456;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final oneCard = find.byKey(ValueKey('asmr-work-${one.workKey}'));
        final japaneseCard = find.byKey(
          ValueKey('asmr-work-${japanese.workKey}'),
        );
        await pumpUntilFound(tester, japaneseCard);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TopPageHeader>(find.byType(TopPageHeader))
              .topCapsuleData,
          fixture.languageProvider.tr('asmr_header_stats_combined', {
            'count': '123456',
          }),
        );
        final oneElement = tester.element(oneCard);
        final japaneseElement = tester.element(japaneseCard);
        controller
          ..publishedWorks = [japanese, one]
          ..publish('Reordered sources');
        await tester.pumpAndSettle();
        expect(tester.element(oneCard), same(oneElement));
        expect(tester.element(japaneseCard), same(japaneseElement));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'online library keeps available cards and retries a partial failure on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..catalogError = AsmrPartialCatalogException([
            AsmrCatalogSource.japaneseAsmr,
          ]);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final feedback = find.byType(AppFeedbackSurface);
        await pumpUntilFound(tester, feedback);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TopPageHeader>(find.byType(TopPageHeader))
              .topCapsuleData,
          fixture.languageProvider.tr('asmr_header_stats_loaded', {
            'count': '1',
          }),
        );
        expect(find.text('Published work'), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('online_audio_library')),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: feedback,
            matching: find.text(
              fixture.languageProvider.tr('japanese_asmr_unavailable_title'),
            ),
          ),
          findsOneWidget,
        );
        final retryIcon = find.descendant(
          of: feedback,
          matching: find.byIcon(Icons.refresh_rounded),
        );
        expect(retryIcon, findsOneWidget);
        await tester.tap(retryIcon);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(controller.refreshCount, 1);
        expect(find.text('Published work'), findsOneWidget);
        expect(
          find.text(
            fixture.languageProvider.tr('japanese_asmr_unavailable_title'),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR.ONE server error shows header feedback once and displays Japanese ASMR total count on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 40
          ..combinedTotalCount = 5821
          ..hasMore = true
          ..catalogError = AsmrPartialCatalogException(
            const [AsmrCatalogSource.asmrOne],
            causes: const {
              AsmrCatalogSource.asmrOne: AsmrApiException(
                'ASMR API server error (502).',
                statusCode: 502,
                source: AsmrCatalogSource.asmrOne,
              ),
            },
          );
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final feedback = find.byType(AppFeedbackSurface);
        await pumpUntilFound(tester, feedback);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TopPageHeader>(find.byType(TopPageHeader))
              .topCapsuleData,
          fixture.languageProvider.tr('asmr_header_stats_combined', {
            'count': '5821',
          }),
        );
        expect(
          find.descendant(
            of: feedback,
            matching: find.text('ASMR.ONE 服务器异常'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: feedback,
            matching: find.byIcon(Icons.refresh_rounded),
          ),
          findsOneWidget,
        );
        expect(tester.widget<AppFeedbackSurface>(feedback).title, isNull);
        expect(find.text('Published work 1'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(feedback, findsNothing);
        // Subsequent paging while ASMR.ONE stays unavailable must not re-pop the header feedback.
        await controller.loadMoreCategory(AsmrCategoryType.collected);
        await tester.pumpAndSettle();
        expect(feedback, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR empty filtered page allows explicit paging on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 0
          ..hasMore = true;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final button = find.byKey(const ValueKey('asmr_empty_load_more'));
        await pumpUntilFound(tester, button);
        await tester.pumpAndSettle();
        expect(controller.loadMoreCount, 0);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(controller.loadMoreCount, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR route transitions retain cards while data theme and width stay reactive on $platform',
      (tester) async {
        setTestViewport(tester, const Size(450, 650));
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 30;
        final fixture = AppRuntimeWidgetTestFixture();
        final dark = ValueNotifier(false);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        addTearDown(dark.dispose);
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
              child: const AsmrTab(),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        final cards = find.byType(LibraryLikeMetadataWorkCardContent);
        expect(cards, findsWidgets);
        final width = tester.getSize(cards.first).width;
        var cardBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is LibraryLikeMetadataWorkCardContent) {
            cardBuilds++;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        for (var round = 0; round < 2; round++) {
          final context = tester.element(find.byType(AsmrTab));
          final navigator = Navigator.of(context);
          unawaited(
            navigator.push<void>(
              buildAppPageRoute(
                context: context,
                child: const Scaffold(body: Text('Cover ASMR')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          navigator.pop();
          await tester.pumpAndSettle();
        }
        expect(cardBuilds, 0);

        final context = tester.element(find.byType(AsmrTab));
        final navigator = Navigator.of(context);
        unawaited(
          navigator.push<void>(
            buildAppPageRoute(
              context: context,
              child: const Scaffold(body: Text('Cover changed ASMR')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        controller.publish('Updated while covered');
        await tester.pumpAndSettle();
        expect(
          find.text('Updated while covered', skipOffstage: false),
          findsNothing,
        );
        navigator.pop();
        await pumpUntilFound(tester, find.text('Updated while covered'));
        await tester.pumpAndSettle();

        dark.value = true;
        await tester.pumpAndSettle();
        expect(
          Theme.of(tester.element(cards.first)).brightness,
          Brightness.dark,
        );
        final region = tester.widget<UnifiedContextMenuRegion>(
          find
              .ancestor(
                of: cards.first,
                matching: find.byType(UnifiedContextMenuRegion),
              )
              .first,
        );
        expect(
          ((region.child as DecoratedBox).decoration as BoxDecoration).color,
          ThemeData.dark().colorScheme.surface,
        );
        tester.view.physicalSize = const Size(1280, 650);
        await tester.pumpAndSettle();
        expect(tester.getSize(cards.first).width, isNot(width));
        controller.publish('Updated work');
        await pumpUntilFound(tester, find.text('Updated work'));
        expect(find.text('Published work'), findsNothing);
        expect(cardBuilds, greaterThan(0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR cached category opens in its preparation frame on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        controller.setPageLanguage(fixture.languageProvider.language);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        final navigation = Object();
        interaction.beginNavigation(navigation);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        expect(find.text('Published work'), findsOneWidget);
        expect(controller.initializations, 0);
        expect(controller.categoryLoads, 0);
        interaction.cancelNavigation(navigation);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR activation completion waits for a subsequent navigation on $platform',
      (tester) async {
        final activation = Completer<void>();
        final controller = _PresentationController(createTestAsmrServices())
          ..cacheValid = false
          ..pendingInitialization = activation;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pump();
        expect(controller.initializations, 1);
        final navigation = Object();
        interaction.beginNavigation(navigation);
        activation.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(controller.categoryLoads, 0);
        expect(find.text('Published work'), findsNothing);
        interaction.cancelNavigation(navigation);
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        expect(controller.initializations, 1);
        expect(controller.categoryLoads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    for (final hidden in [true, false]) {
      testWidgets(
        'ASMR stale activation failure can recover (${hidden ? 'hidden' : 'new navigation'}) on $platform',
        (tester) async {
          final activation = Completer<void>();
          final controller = _PresentationController(createTestAsmrServices())
            ..cacheValid = false
            ..pendingInitialization = activation;
          final fixture = AppRuntimeWidgetTestFixture();
          final active = ValueNotifier<int>(0);
          addTearDown(controller.dispose);
          addTearDown(fixture.dispose);
          addTearDown(active.dispose);
          await tester.pumpWidget(
            fixture.build(
              pageStack(active),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await tester.pump();
          expect(controller.initializations, 1);
          final navigation = Object();
          if (hidden) {
            active.value = 1;
          } else {
            interaction.beginGeneration();
            interaction.beginNavigation(navigation);
          }
          await tester.pump();
          controller.pendingInitialization = null;
          activation.completeError(StateError('obsolete activation failed'));
          await tester.pump();
          expect(
            find.text(fixture.languageProvider.tr('retry')),
            findsNothing,
          );
          if (hidden) {
            active.value = 0;
          } else {
            interaction.cancelNavigation(navigation);
          }
          await pumpUntilFound(tester, find.text('Published work'));
          await tester.pumpAndSettle();
          expect(controller.initializations, 2);
          expect(controller.categoryLoads, 1);
          expect(
            find.text(fixture.languageProvider.tr('retry')),
            findsNothing,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'ASMR visible initialization failure offers a scoped retry on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..cacheValid = false
          ..initializationError = StateError('preferences unavailable');
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        final retry = find.text(fixture.languageProvider.tr('retry'));
        expect(retry, findsOneWidget);
        expect(controller.categoryLoads, 0);
        controller.initializationError = null;
        await tester.tap(retry);
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        expect(controller.initializations, 2);
        expect(controller.categoryLoads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    for (final displayMode in WorkLibraryDisplayMode.values) {
      testWidgets(
        'ASMR card play uses a temporary session and add creates a playlist in $displayMode on $platform',
        (tester) async {
          final controller = _PresentationController(createTestAsmrServices());
          final fixture = AppRuntimeWidgetTestFixture();
          fixture.settings
            ..workLibraryDisplayMode = displayMode
            ..syncSlice(isInitialized: true);
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(
            notificationsChannel,
            (_) async => {'ok': true, 'value': null},
          );
          addTearDown(
            () => messenger.setMockMethodCallHandler(notificationsChannel, null),
          );
          addTearDown(controller.dispose);
          addTearDown(fixture.dispose);
          await tester.pumpWidget(
            fixture.build(
              const AsmrTab(),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
                asmrPlaybackCoordinatorProvider.overrideWithValue(
                  AsmrPlaybackCoordinator(
                    source: controller,
                    launcher: fixture.playback,
                  ),
                ),
              ],
            ),
          );
          await pumpUntilFound(tester, find.text('Published work'));
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          fixture.playback.detachCommandPort();
          fixture.playback.attachPlaybackCommands(
            prepareSession:
                (
                  session, {
                  required nextPath,
                  autoPlay = true,
                  forceStartAtZero = false,
                  showLoading = true,
                  targetQueueIndex,
                }) async {
                  session.currentTrackPath = nextPath;
                  return true;
                },
            pauseSession: (_) async {},
            startSession: (_, {required shouldStartTriggerCountdown}) async =>
                true,
            resolveAdvance: (_, {required forward}) => null,
            hasAdjacent: (_, {required forward}) => false,
          );
          final actions = find.byType(LibraryLikeCardActions);
          final playButton = find.descendant(
            of: actions,
            matching: find.byTooltip(fixture.languageProvider.tr('play')),
          );
          final addButton = find.descendant(
            of: actions,
            matching: find.byTooltip(fixture.languageProvider.tr('add')),
          );
          await tester.tap(playButton);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 350));
          final temporary = fixture.playback.activeSessions.single;
          expect(temporary.isTemporary, isTrue);
          expect(temporary.customQueueTracks?.map((track) => track.path), [
            'one',
            'two',
          ]);
          expect(controller.historyCount, 1);
          expect(find.byType(WorkDetailPage), findsNothing);
          await tester.tap(playButton);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 350));
          expect(fixture.playback.activeSessions.single, same(temporary));
          await tester.tap(addButton);
          await tester.pumpAndSettle();
          expect(
            fixture.playback.activeSessions.where(
              (session) => !session.isTemporary,
            ),
            hasLength(1),
          );
          expect(
            fixture.playback.activeSessions
                .where((session) => session.isTemporary)
                .single,
            same(temporary),
          );
          expect(find.byType(WorkDetailPage), findsNothing);
          await tester.longPress(find.text('Published work'));
          await tester.pump();
          final disabled = tester.widget<LibraryLikeCardActions>(actions);
          expect(disabled.onAdd, isNull);
          expect(disabled.onPlay, isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'ASMR card exposes compact add and play buttons and retains its menu on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final collections = TestCollectionStore();
        addTearDown(collections.dispose);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrPlaybackCoordinatorProvider.overrideWithValue(
                AsmrPlaybackCoordinator(source: controller, launcher: fixture.playback),
              ),
              collectionStoreProvider.overrideWithValue(collections),
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();

        final contentFinder = find.byType(LibraryLikeMetadataWorkCardContent);
        final contentRect = tester.getRect(contentFinder.first);
        final actions = find.descendant(
          of: contentFinder.first,
          matching: find.byType(LibraryLikeCardActions),
        );
        expect(actions, findsOneWidget);
        for (final action in ['add', 'play']) {
          expect(
            find.descendant(
              of: actions,
              matching: find.byTooltip(fixture.languageProvider.tr(action)),
            ),
            findsOneWidget,
          );
        }
        expect(contentRect.height, LibraryLikeCardMetrics.coverHeight);
        final titleRect = tester.getRect(find.text('Published work'));
        expect(
          titleRect.left,
          contentRect.left +
              LibraryLikeCardMetrics.coverHeight *
                  LibraryLikeCardMetrics.coverAspectRatio +
              10,
        );
        expect(titleRect.top, contentRect.top);
        final before = contentRect;

        final menuRegion = find.ancestor(
          of: contentFinder.first,
          matching: find.byType(UnifiedContextMenuRegion),
        );
        expect(menuRegion, findsOneWidget);
        final shell = tester.widget<UnifiedContextMenuRegion>(menuRegion);
        expect(shell.enabled, isTrue);
        expect(await shell.buildEntries(), isNotEmpty);
        final favoriteLabel = fixture.languageProvider.tr('collection_choose');
        final favoriteMenuAction = find.text(favoriteLabel).hitTestable();
        final downloadLabel = fixture.languageProvider.tr('download');
        if (platform == TargetPlatform.android) {
          await tester.drag(menuRegion, const Offset(-150, 0));
        } else {
          await tester.tap(
            find.text('Published work'),
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        }
        await tester.pumpAndSettle();
        if (platform == TargetPlatform.windows) {
          expect(favoriteMenuAction, findsOneWidget);
          final play = find.text(fixture.languageProvider.tr('play'));
          final add = find.text(
            fixture.languageProvider.tr('collection_add_playlist'),
          );
          expect(
            tester.getTopLeft(play).dy,
            lessThan(tester.getTopLeft(add).dy),
          );
          expect(
            tester.getTopLeft(add).dy,
            lessThan(tester.getTopLeft(favoriteMenuAction).dy),
          );
          expect(find.text(downloadLabel), findsNothing);
        } else {
          expect(find.byTooltip(favoriteLabel), findsNothing);
          expect(find.byTooltip(downloadLabel), findsNothing);
          expect(tester.getRect(contentFinder.first), before);
          expect(controller.favoriteToggles, 0);
        }
        if (platform == TargetPlatform.windows) {
          await tester.tap(favoriteMenuAction);
          await tester.pumpAndSettle();
          expect(
            find.text(fixture.languageProvider.tr('collection_choose')),
            findsOneWidget,
          );
          expect(controller.favoriteToggles, 0);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('ASMR rebuilds keep published cards during interaction', (
    tester,
  ) async {
    final categoryLoad = Completer<void>();
    final controller = _PresentationController(createTestAsmrServices())
      ..cacheValid = false
      ..pendingCategoryLoad = categoryLoad;
    final fixture = AppRuntimeWidgetTestFixture();
    final padding = ValueNotifier<double>(0);
    final activeTab = ValueNotifier<int>(0);
    addTearDown(() {
      padding.dispose();
      activeTab.dispose();
      controller.dispose();
      fixture.dispose();
    });
    final motion = Object();
    interaction.beginInteraction(motion);
    await tester.pumpWidget(
      fixture.build(
        ValueListenableBuilder<double>(
          valueListenable: padding,
          builder: (context, value, _) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              padding: EdgeInsets.only(right: value),
            ),
            child: pageStack(activeTab),
          ),
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(controller.categoryReads, 0);
    expect(find.text('Published work'), findsNothing);

    interaction.cancelInteraction(motion);
    categoryLoad.complete();
    await pumpUntilFound(tester, find.text('Published work'));
    final readsBeforeMotion = controller.categoryReads;
    interaction.beginInteraction(motion);
    controller.publish('Deferred work');
    controller.publish('Newest work');
    padding.value = 1;
    await tester.pump(const Duration(milliseconds: 20));
    expect(controller.categoryReads, readsBeforeMotion);
    expect(find.text('Published work'), findsOneWidget);
    expect(find.text('Deferred work'), findsNothing);
    expect(find.text('Newest work'), findsNothing);

    interaction.cancelInteraction(motion);
    await pumpUntilFound(tester, find.text('Newest work'));
    expect(find.text('Published work'), findsNothing);

    activeTab.value = 1;
    await tester.pump();
    await tester.pump();
    final readsWhileHidden = controller.categoryReads;
    controller.publish('Return work');
    await tester.pump();
    expect(controller.categoryReads, readsWhileHidden);
    interaction.beginInteraction(motion);
    activeTab.value = 0;
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('Newest work'), findsOneWidget);
    expect(find.text('Return work'), findsNothing);
    interaction.cancelInteraction(motion);
    await pumpUntilFound(tester, find.text('Return work'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'ASMR loads on demand after its entrance on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..cacheValid = false;
        final fixture = AppRuntimeWidgetTestFixture();
        final activeTab = ValueNotifier<int>(0);
        final completed = <int>[];
        addTearDown(activeTab.dispose);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            AppFadeThroughIndexedStack.lazy(
              indexListenable: activeTab,
              separateHeader: true,
              itemCount: 2,
              onTransitionCompleted: completed.add,
              itemBuilder: (_, index) => index == 0
                  ? const Center(child: Text('Local page'))
                  : AsmrTab(
                      key: const ValueKey('prepared_asmr'),
                      tabIndex: 1,
                      activeTabIndexListenable: activeTab,
                    ),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        expect(find.byType(AsmrTab, skipOffstage: false), findsNothing);
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(find.byType(AsmrTab, skipOffstage: false), findsNothing);
        expect(find.text('Local page'), findsOneWidget);
        expect(activeTab.value, 0);
        expect(completed, isEmpty);
        expect(controller.initializations, 0);
        expect(controller.categoryLoads, 0);
        expect(controller.accountRestores, 0);

        controller.publish('Activated work');
        await tester.pumpAndSettle();
        expect(controller.categoryReads, 0);
        expect(controller.initializations, 0);
        expect(controller.categoryLoads, 0);
        expect(controller.accountRestores, 0);

        activeTab.value = 1;
        await tester.pump();
        expect(find.byType(AsmrTab), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.initializations, 0);
        expect(controller.categoryLoads, 0);
        expect(controller.accountRestores, 0);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(activeTab.value, 1);
        expect(completed, [1]);
        expect(controller.initializations, 1);
        expect(controller.categoryLoads, 1);
        expect(controller.accountRestores, 1);
        expect(controller.categoryReads, greaterThan(0));
        expect(find.text('Activated work'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR filter-only search pages past zero matches without refiltering the prefix on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        var oldFilterReads = 0;
        final first = _FilterProbeWork(() => oldFilterReads++);
        final next = AsmrWork.fromJson(const {
          'id': 42,
          'title': 'Subtitled result',
          'hasSubtitle': true,
        });
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = immutableList([first])
          ..paginationToken = Object()
          ..hasMore = true
          ..remainingPages = [
            [
              AsmrWork.fromJson(const {'id': 43, 'title': 'Also no subtitles'}),
            ],
            [next],
          ];
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrSearchPage(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('search_other_filters')));
        await tester.pumpAndSettle();
        final subtitles = find.byKey(const ValueKey('search_subtitle_filter'));
        if (platform == TargetPlatform.android) {
          await tester.drag(subtitles, const Offset(0, -100));
        } else {
          for (var step = 0; step < 2; step++) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: tester.getCenter(subtitles),
                scrollDelta: const Offset(0, 120),
              ),
            );
          }
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('app_search_confirm')));
        await pumpUntilFound(tester, find.text('Subtitled result'));
        expect(find.text('No subtitles'), findsNothing);
        expect(find.text('Also no subtitles'), findsNothing);
        expect(controller.loadMoreCount, 2);
        expect(oldFilterReads, 1);
        expect(fixture.settings.slice.state.asmrSearchHistory, isEmpty);

        final page = AsmrWorkSnapshot(controller.publishedWorks!);
        final updated = page.updated(
          replacements: {
            page.length - 1: AsmrWork.fromJson({
              ...next.toJson(),
              'title': 'Updated subtitled result',
            }),
          },
        );
        controller
          ..appendedTo = (token: controller.paginationToken!, length: page.length)
          ..paginationToken = Object()
          ..publishedWorks = updated
          ..publish('Result metadata updated');
        await pumpUntilFound(tester, find.text('Updated subtitled result'));
        expect(oldFilterReads, 1);

        controller
          ..appendedTo = (
            token: controller.paginationToken!,
            length: updated.length,
          )
          ..paginationToken = Object()
          ..publishedWorks = updated.updated(
            additions: [
              AsmrWork.fromJson(const {
                'id': 44,
                'title': 'New subtitled result',
                'hasSubtitle': true,
              }),
            ],
            replacements: {
              updated.length - 1: AsmrWork.fromJson({
                ...updated.last.toJson(),
                'hasSubtitle': false,
              }),
            },
          )
          ..publish('Result filter membership updated');
        await pumpUntilFound(tester, find.text('New subtitled result'));
        expect(find.text('Updated subtitled result'), findsNothing);

        controller
          ..appendedTo = null
          ..paginationToken = Object()
          ..publishedWorks = immutableList([
            AsmrWork.fromJson(const {
              'id': 41,
              'title': 'Subtitles now available',
              'hasSubtitle': true,
            }),
          ])
          ..publish('Refreshed results');
        await pumpUntilFound(tester, find.text('Subtitles now available'));
        expect(find.text('Subtitled result'), findsNothing);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR search starts with suggestions and only confirms nonempty drafts on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        fixture.settings.asmrSearchHistory = const ['Voice Actor, Sleep'];
        fixture.settings.syncSlice();
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        final loads = controller.categoryLoads;
        final reads = controller.categoryReads;
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        AppSearchPageScaffold<AsmrCategoryType> search() =>
            tester.widget(find.byType(AppSearchPageScaffold<AsmrCategoryType>));
        expect(
          find.byKey(const ValueKey('asmr_search_collected')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('asmr_search_history')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('asmr_search_voice_actors')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('asmr_search_tags')), findsOneWidget);
        expect(search().categories, isNotEmpty);
        expect(search().onConfirm, isNull);
        expect(controller.categoryReads, reads);
        expect(controller.categoryLoads, loads);
        expect(controller.suggestionLoads, 1);
        final historyItem = find.descendant(
          of: find.byKey(const ValueKey('asmr_search_history')),
          matching: find.text('Voice Actor, Sleep'),
        );
        await tester.tap(historyItem);
        await tester.pumpAndSettle();
        expect(search().controller.text, 'Voice Actor, Sleep');
        expect(controller.lastSearchQuery, 'Voice Actor, Sleep');
        expect(
          find.byKey(const ValueKey('asmr_search_collected')),
          findsOneWidget,
        );
        await tester.tapAt(
          tester
                  .getRect(
                    find.byKey(const ValueKey('app_search_element_summary')),
                  )
                  .centerRight -
              const Offset(16, 0),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Voice Actor, Sleep ');
        await tester.pumpAndSettle();
        expect(search().onConfirm, isNotNull);
        expect(
          tester
              .widget<AppSearchSuggestionSection>(
                find.byKey(const ValueKey('asmr_search_tags')),
              )
              .isSelected('Sleep'),
          isTrue,
        );
        tester
            .widget<AppSearchSuggestionSection>(
              find.byKey(const ValueKey('asmr_search_tags')),
            )
            .onToggle('Sleep');
        await tester.pumpAndSettle();
        expect(search().controller.text, 'Voice Actor');
        search().onConfirm!();
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Voice Actor');
        expect(
          find.byKey(const ValueKey('asmr_search_collected')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('asmr_search_suggestions')),
          findsNothing,
        );
        await tester.tapAt(
          tester
                  .getRect(
                    find.byKey(const ValueKey('app_search_element_summary')),
                  )
                  .centerRight -
              const Offset(16, 0),
        );
        await tester.pumpAndSettle();
        expect(search().controller.text, 'Voice Actor');
        await tester.enterText(find.byType(TextField), 'Unconfirmed');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('asmr_search_collected')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('asmr_search_suggestions')),
          findsOneWidget,
        );
        expect(
          fixture.settings.slice.state.asmrSearchHistory,
          isNot(contains('Unconfirmed')),
        );
        final loadsBeforeClear = controller.categoryLoads;
        if (platform == TargetPlatform.windows) {
          await tester.tap(
            historyItem,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(historyItem);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除这条历史'));
        await tester.pumpAndSettle();
        expect(fixture.settings.slice.state.asmrSearchHistory, ['Voice Actor']);
        expect(search().controller.text, 'Unconfirmed');
        expect(controller.categoryLoads, loadsBeforeClear);
        final historyBeforeClear =
            fixture.settings.slice.state.asmrSearchHistory;
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('asmr_search_history')),
            matching: find.byTooltip('清空'),
          ),
        );
        await tester.pumpAndSettle();
        expect(fixture.settings.slice.state.asmrSearchHistory, isEmpty);
        expect(search().controller.text, 'Unconfirmed');
        expect(find.text('搜索历史已清空'), findsOneWidget);
        await tester.tap(find.text('撤销 (5s)'));
        await tester.pumpAndSettle();
        expect(
          fixture.settings.slice.state.asmrSearchHistory,
          historyBeforeClear,
        );
        expect(search().controller.text, 'Unconfirmed');
        expect(controller.categoryLoads, loadsBeforeClear);
        search().onCloseOrClear();
        await tester.pumpAndSettle();
        expect(search().controller.text, isEmpty);
        expect(search().onConfirm, isNull);
        expect(controller.suggestionLoads, 1);
        await tester.enterText(find.byType(TextField), 'Voice Actor');
        await tester.pumpAndSettle();
        await tester.tap(find.text('至少包含 0'));
        await tester.pumpAndSettle();
        tester
            .widget<AppSearchSuggestionSection>(
              find.byKey(const ValueKey('asmr_search_tags')),
            )
            .onToggle('Sleep');
        await tester.pumpAndSettle();
        expect(find.text('必须包含 1'), findsOneWidget);
        expect(find.text('至少包含 1'), findsOneWidget);
        search().onConfirm!();
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Voice Actor （Sleep）');
        final summary = find.byKey(
          const ValueKey('app_search_element_summary'),
        );
        final sleep = find.descendant(
          of: summary,
          matching: find.widgetWithText(InputChip, 'Sleep'),
        );
        tester.widget<InputChip>(sleep).onDeleted!();
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Voice Actor');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR drafts isolate suggestion and page rebuilds on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        AppSearchSuggestionSection tags() =>
            tester.widget(find.byKey(const ValueKey('asmr_search_tags')));
        AppSearchPageScaffold<AsmrCategoryType> search() =>
            tester.widget(find.byType(AppSearchPageScaffold<AsmrCategoryType>));
        final initialTags = tags();
        controller.publish('Unrelated work update');
        await tester.pumpAndSettle();
        expect(identical(tags(), initialTags), isTrue);
        fixture.settings.autoCheckUpdates = true;
        fixture.settings.syncSlice();
        await tester.pumpAndSettle();
        expect(identical(tags(), initialTags), isTrue);

        await tester.enterText(find.byType(TextField), 'S');
        await tester.pumpAndSettle();
        final draftPage = search();
        final queryChanges = controller.searchQueryChanges;
        await tester.enterText(find.byType(TextField), 'Sleep');
        await tester.pumpAndSettle();
        expect(identical(search(), draftPage), isTrue);
        expect(tags().isSelected('Sleep'), isTrue);
        expect(
          tester
              .widget<AppElementChip>(
                find.widgetWithText(AppElementChip, 'Sleep'),
              )
              .selected,
          isTrue,
        );
        expect(controller.searchQueryChanges, queryChanges);

        controller.suggestionsError = StateError('Offline refresh');
        controller.publish('Suggestion error');
        await tester.pumpAndSettle();
        expect(tags().errorText, isNotNull);
        controller.suggestionsError = null;

        controller.publishSuggestions(
          AsmrSearchSuggestions(voiceActors: ['New Voice'], tags: ['New Tag']),
        );
        await tester.pumpAndSettle();
        expect(tags().items, ['New Tag']);
        expect(tags().errorText, isNull);
        fixture.settings.asmrSearchHistory = const ['New history'];
        fixture.settings.syncSlice();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppSearchSuggestionSection>(
                find.byKey(const ValueKey('asmr_search_history')),
              )
              .items,
          ['New history'],
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR search suggestion failures offer shared retry without blocking submission on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        final controller = _PresentationController(createTestAsmrServices())
          ..suggestionsError = StateError('Offline suggestions');
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        final voices = tester.widget<AppSearchSuggestionSection>(
          find.byKey(const ValueKey('asmr_search_voice_actors')),
        );
        final tags = tester.widget<AppSearchSuggestionSection>(
          find.byKey(const ValueKey('asmr_search_tags')),
        );
        expect(voices.errorText, isNotNull);
        expect(tags.errorText, isNotNull);
        expect(voices.items, ['Voice Actor']);
        expect(tags.items, ['Sleep']);
        voices.onRetry!();
        expect(controller.suggestionLoads, 2);
        expect(controller.forcedSuggestionLoads, 1);
        await tester.enterText(find.byType(TextField), 'Manual search');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Manual search');
        expect(
          find.byKey(const ValueKey('asmr_search_collected')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR search shows initial hot suggestions while refresh is pending and preserves selection on $platform',
      (tester) async {
        final refresh = Completer<void>();
        final controller = _PresentationController(createTestAsmrServices())
          ..pendingSuggestionsLoad = refresh;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await pumpUntilFound(
          tester,
          find.byKey(const ValueKey('asmr_search_voice_actors')),
        );
        AppSearchSuggestionSection section(String key) =>
            tester.widget(find.byKey(ValueKey(key)));
        expect(section('asmr_search_voice_actors').items, ['Voice Actor']);
        expect(section('asmr_search_tags').items, ['Sleep']);
        expect(section('asmr_search_voice_actors').isLoading, isFalse);
        expect(section('asmr_search_tags').isLoading, isFalse);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(controller.suggestionLoads, 1);
        await tester.pumpAndSettle();
        section('asmr_search_tags').onToggle('Sleep');
        await tester.pumpAndSettle();
        refresh.complete();
        controller.publishSuggestions(
          AsmrSearchSuggestions(
            voiceActors: ['Refreshed Voice'],
            tags: ['Sleep', 'Refreshed Tag'],
          ),
        );
        await tester.pumpAndSettle();
        expect(section('asmr_search_voice_actors').items, ['Refreshed Voice']);
        expect(section('asmr_search_tags').items, ['Sleep', 'Refreshed Tag']);
        expect(section('asmr_search_tags').isSelected('Sleep'), isTrue);
        expect(section('asmr_search_tags').maxExpandedItems, 30);
        expect(section('asmr_search_voice_actors').maxExpandedItems, 30);
        expect(
          tester
              .widget<AppSearchPageScaffold<AsmrCategoryType>>(
                find.byType(AppSearchPageScaffold<AsmrCategoryType>),
              )
              .controller
              .text,
          'Sleep',
        );
        expect(controller.suggestionLoads, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    for (final retryViaButton in [false, true]) {
      testWidgets(
        'ASMR failed search retries via ${retryViaButton ? 'button' : 'same query'} once on $platform',
        (tester) async {
          final controller = _PresentationController(createTestAsmrServices());
          final fixture = AppRuntimeWidgetTestFixture();
          addTearDown(controller.dispose);
          addTearDown(fixture.dispose);
          await tester.pumpWidget(
            fixture.build(
              const AsmrTab(),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await pumpUntilFound(tester, find.text('Published work'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
          await tester.pumpAndSettle();
          controller
            ..cacheValid = false
            ..workCount = 0
            ..catalogError = StateError('search failed');
          AppSearchPageScaffold<AsmrCategoryType> search() => tester.widget(
            find.byType(AppSearchPageScaffold<AsmrCategoryType>),
          );
          search().onSubmitted('Failed query');
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          expect(controller.categoryRequestQueries, contains('Failed query'));
          expect(controller.refreshCount, 0);
          final feedback = find.byType(AppFeedbackSurface);
          expect(feedback, findsOneWidget);
          expect(tester.getTopLeft(feedback).dy, lessThan(100));
          final retry = find.descendant(
            of: feedback,
            matching: find.text(fixture.languageProvider.tr('retry')),
          );
          expect(retry, findsOneWidget);
          expect(
            find.text(fixture.languageProvider.tr('asmr_empty_category')),
            findsOneWidget,
          );

          final pending = Completer<void>();
          controller.pendingRefresh = pending;
          if (retryViaButton) {
            await tester.tap(retry);
            await tester.tap(retry);
          } else {
            search().onSubmitted('Failed query');
            search().onSubmitted('Failed query');
          }
          await tester.pump(interaction.idleDelay);
          await tester.pump();
          expect(controller.refreshCount, 1);
          search().onSubmitted('Failed query');
          await tester.pump();
          expect(controller.refreshCount, 1);
          pending.complete();
          await tester.pumpAndSettle();
          expect(controller.catalogError, isNull);
          expect(retry, findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'ASMR submitted search keeps loading until data and hides it when editing on $platform',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = platform == TargetPlatform.android
            ? const Size(390, 820)
            : const Size(1280, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        final load = Completer<void>();
        controller
          ..cacheValid = false
          ..pendingCategoryLoad = load;
        final search = tester.widget<AppSearchPageScaffold<AsmrCategoryType>>(
          find.byType(AppSearchPageScaffold<AsmrCategoryType>),
        );
        search.onSubmitted('Pending query');
        await tester.pump();
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        final results = find.byKey(const ValueKey('asmr_search_collected'));
        expect(
          find.descendant(
            of: results,
            matching: find.byKey(const ValueKey('loading')),
          ),
          findsOneWidget,
        );
        await tester.pump(kAppFadeDuration);
        final placeholders = find.descendant(
          of: results,
          matching: find.byType(LibraryLikeSkeletonCard),
        );
        expect(
          tester.getBottomLeft(placeholders.last).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(results).dy),
        );
        await tester.tapAt(
          tester
                  .getRect(
                    find.byKey(const ValueKey('app_search_element_summary')),
                  )
                  .centerRight -
              const Offset(16, 0),
        );
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'New draft');
        await tester.pumpAndSettle();
        expect(results, findsNothing);
        load.complete();
        controller.publish('Old result finished');
        await tester.pumpAndSettle();
        expect(results, findsNothing);
        expect(
          find.byKey(const ValueKey('asmr_search_suggestions')),
          findsOneWidget,
        );
        expect(find.text('Old result finished'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR drafts stay unsubmitted across language route and sorting changes on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {'app_language': 'zh'});
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        AppSearchPageScaffold<AsmrCategoryType> search() =>
            tester.widget(find.byType(AppSearchPageScaffold<AsmrCategoryType>));
        controller.searchQueries.clear();
        controller.categoryRequestQueries.clear();
        await tester.enterText(find.byType(TextField), 'Sleep');
        await fixture.languageProvider.setLanguage(AppLanguage.en);
        search().onCategorySelected!(AsmrCategoryType.favorites);
        await tester.pumpAndSettle();
        final navigator = Navigator.of(tester.element(find.byType(TextField)));
        unawaited(
          navigator.push(
            PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => const SizedBox.shrink(),
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
            ),
          ),
        );
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 1));
        expect(controller.searchQueries, isEmpty);
        expect(controller.categoryRequestQueries, isEmpty);
        search().onConfirm!();
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Sleep');
        await tester.tapAt(
          tester
                  .getRect(
                    find.byKey(const ValueKey('app_search_element_summary')),
                  )
                  .centerRight -
              const Offset(16, 0),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Disposed pending');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.searchQueries, isNot(contains('Disposed pending')));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR category switches retain widgets and publish hidden updates on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        void select(AsmrCategoryType category) => tester
            .widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
              find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
            )
            .onSelected(category);
        Future<void> settleCategory() async {
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
        }

        final collected = find.byKey(
          const ValueKey(AsmrCategoryType.collected),
          skipOffstage: false,
        );
        final initialWidget = tester.widget(collected);
        final initialState = tester.state(collected);
        select(AsmrCategoryType.recommendation);
        await settleCategory();
        select(AsmrCategoryType.collected);
        await settleCategory();
        final initialReads = controller.categoryReads;
        for (var i = 0; i < 3; i++) {
          select(AsmrCategoryType.recommendation);
          await settleCategory();
          select(AsmrCategoryType.collected);
          await settleCategory();
        }
        expect(tester.widget(collected), same(initialWidget));
        expect(tester.state(collected), same(initialState));
        expect(controller.categoryReads, initialReads);

        select(AsmrCategoryType.recommendation);
        await settleCategory();
        controller.publish('Newest work');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: collected,
            matching: find.text('Published work', skipOffstage: false),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        select(AsmrCategoryType.collected);
        await settleCategory();
        expect(find.text('Newest work'), findsOneWidget);
        expect(tester.state(collected), same(initialState));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR cards retain state across column changes on $platform',
      (tester) async {
        setTestViewport(tester, const Size(1280, 800));
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 12;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        final card = find.byKey(
          const ValueKey<String>('asmr-work-source:asmrOne:3'),
        );
        Finder statefulCard() => find
            .descendant(
              of: card,
              matching: find.byWidgetPredicate(
                (widget) => widget is ConsumerStatefulWidget,
              ),
            )
            .first;
        final originalElement = tester.element(card);
        final originalState = tester.state(statefulCard());
        for (final width in [640.0, 1280.0, 1800.0, 640.0]) {
          tester.view.physicalSize = Size(width, 800);
          await tester.pump();
          expect(tester.element(card), same(originalElement));
          expect(tester.state(statefulCard()), same(originalState));
          expect(tester.widget<FadeTransition>(card).opacity.value, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    if (platform == TargetPlatform.windows) {
      testWidgets(
        'ASMR pagination retry is clickable after mouse-wheel scrolling',
        (tester) async {
          final controller = _PresentationController(createTestAsmrServices())
            ..workCount = 30
            ..hasMore = true
            ..needsRetry = true;
          final fixture = AppRuntimeWidgetTestFixture();
          addTearDown(controller.dispose);
          addTearDown(fixture.dispose);
          await tester.pumpWidget(
            fixture.build(
              const AsmrTab(),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await pumpUntilFound(tester, find.text('Published work'));
          await tester.pumpAndSettle();

          final list = find.byKey(
            const PageStorageKey(AsmrCategoryType.collected),
          );
          final position = tester.state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          ).position;
          for (var step = 0; step < 24 && position.pixels < position.maxScrollExtent; step++) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: tester.getCenter(list),
                scrollDelta: const Offset(0, 400),
              ),
            );
            await tester.pumpAndSettle();
          }
          expect(position.pixels, position.maxScrollExtent);
          expect(controller.loadMoreCount, 0);

          final retry = find.byKey(const ValueKey('asmr_load_more_retry'));
          expect(retry.hitTestable(), findsOneWidget);
          await tester.tap(retry, kind: PointerDeviceKind.mouse);
          await tester.pumpAndSettle();
          expect(controller.loadMoreCount, 1);
        },
        variant: kWindowsPlatform,
      );
    }

    for (final count in [100, 1000]) {
      for (final retryFooter in [false, true]) {
        testWidgets(
          'ASMR bottom column resize settles with $count works and retry footer=$retryFooter on $platform',
          (tester) async {
            setTestViewport(tester, const Size(1280, 800));
            final controller = _PresentationController(createTestAsmrServices())
              ..workCount = count
              ..hasMore = retryFooter
              ..needsRetry = retryFooter;
            final fixture = AppRuntimeWidgetTestFixture();
            addTearDown(controller.dispose);
            addTearDown(fixture.dispose);
            await tester.pumpWidget(
              fixture.build(
                const AsmrTab(),
                overrides: [
                  asmrLibraryControllerProvider.overrideWithValue(controller),
                ],
              ),
            );
            await pumpUntilFound(tester, find.text('Published work'));
            await tester.pumpAndSettle();
            ScrollPosition position() => tester
                .stateList<ScrollableState>(find.byType(Scrollable))
                .singleWhere(
                  (state) =>
                      state.position.axis == Axis.vertical &&
                      state.position.hasContentDimensions &&
                      state.position.maxScrollExtent > 1000,
                )
                .position;
            Future<void> scrollToBottom() async {
              for (var attempt = 0; attempt < 5; attempt++) {
                final scroll = position();
                scroll.jumpTo(scroll.maxScrollExtent);
                await tester.pumpAndSettle(
                  const Duration(milliseconds: 20),
                  EnginePhase.sendSemanticsUpdate,
                  const Duration(seconds: 5),
                );
                if (position().extentAfter <= 0.5) break;
              }
              expect(position().extentAfter, lessThanOrEqualTo(0.5));
              expect(
                find.byKey(const ValueKey('asmr_load_more_footer')),
                findsOneWidget,
              );
              expect(tester.takeException(), isNull);
            }

            const wideInnerWidth =
                1280 - LibraryLikeCardMetrics.listHorizontalPadding * 2;
            expect(responsiveLibraryCardColumnCount(wideInnerWidth), greaterThan(1));
            expect(
              responsiveLibraryCardColumnCount(
                640 - LibraryLikeCardMetrics.listHorizontalPadding * 2,
              ),
              1,
            );
            final workSliver = tester.widget<SliverFixedExtentList>(
              find.byType(SliverFixedExtentList),
            );
            expect(
              workSliver.itemExtent,
              LibraryLikeCardMetrics.rootTileHeight,
            );
            expect(
              (workSliver.delegate as SliverChildBuilderDelegate).childCount,
              (count / responsiveLibraryCardColumnCount(wideInnerWidth)).ceil(),
            );
            await scrollToBottom();
            for (final width in [640.0, 1280.0, 640.0, 1280.0]) {
              tester.view.physicalSize = Size(width, 800);
              await tester.pumpAndSettle(
                const Duration(milliseconds: 20),
                EnginePhase.sendSemanticsUpdate,
                const Duration(seconds: 5),
              );
              expect(tester.takeException(), isNull);
              await scrollToBottom();
              expect(find.byType(SliverFixedExtentList), findsOneWidget);
              expect(
                find
                    .byType(LibraryLikeMetadataWorkCardContent)
                    .evaluate()
                    .length,
                lessThan(60),
                reason: 'Jumping to the end must retain only nearby cards.',
              );
              expect(interaction.navigationAllowed.value, isTrue);
            }
            expect(controller.loadMoreCount, 0);
            await tester.pumpWidget(const SizedBox.shrink());
          },
          variant: TargetPlatformVariant({platform}),
        );
      }
    }

    testWidgets(
      'ASMR large library scroll keeps card work within the viewport on $platform',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          platform == TargetPlatform.windows ? 1280 : 450,
          800,
        );
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = [
            for (var index = 0; index < 1000; index++)
              AsmrWork.fromJson({
                'id': index + 1,
                'title': 'Published work $index with a long descriptive title',
                'circle': const {
                  'name': 'A circle with a long descriptive name',
                },
                'vas': const [
                  {'name': 'Voice actor one'},
                  {'name': 'Voice actor two'},
                ],
                'tags': const [
                  {'name': 'Relaxation'},
                  {'name': 'Sleep aid'},
                ],
              }),
          ];
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        final cards = find.byType(LibraryLikeMetadataWorkCardContent);
        await pumpUntilFound(tester, cards);
        await tester.pumpAndSettle();
        expect(
          find.ancestor(of: cards, matching: find.byType(PhysicalShape)),
          findsNothing,
          reason:
              'The rounded card background is painted without clipping; '
              'each visible row must avoid a second shaped physical surface.',
        );
        for (final card in cards.evaluate()) {
          Element? cardHost;
          card.visitAncestorElements((ancestor) {
            final key = ancestor.widget.key;
            if (ancestor.widget is FadeTransition &&
                key is ValueKey<String> &&
                key.value.startsWith('asmr-work-')) {
              cardHost = ancestor;
              return false;
            }
            return true;
          });
          expect(cardHost, isNotNull);
          expect(
            (cardHost!.widget as FadeTransition).child,
            isA<RepaintBoundary>(),
          );
          var boundaries = 0;
          cardHost!.visitAncestorElements((ancestor) {
            if (ancestor.widget is SliverFixedExtentList) return false;
            if (ancestor.widget is RepaintBoundary) boundaries++;
            return true;
          });
          expect(
            boundaries,
            0,
            reason:
                'Each card keeps its own paint isolation; the sliver must '
                'avoid adding a second boundary around the same card row.',
          );
        }
        final categoryReads = controller.categoryReads;
        final existingCards = cards.evaluate().toSet();
        var existingCardBuilds = 0;
        var newCardBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is! LibraryLikeMetadataWorkCardContent) return;
          if (existingCards.contains(element)) {
            existingCardBuilds++;
          } else {
            newCardBuilds++;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        final list = find.byKey(
          const PageStorageKey(AsmrCategoryType.collected),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(list) + const Offset(0, 100),
        );
        for (final direction in [-1, 1]) {
          for (var frame = 0; frame < 16; frame++) {
            await gesture.moveBy(Offset(0, direction * 30));
            await tester.pump(const Duration(milliseconds: 16));
            expect(cards.evaluate().length, lessThan(60));
          }
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(controller.categoryReads, categoryReads);
        expect(existingCardBuilds, 0);
        expect(newCardBuilds, greaterThan(0));
        expect(newCardBuilds, lessThan(60));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR offscreen load-more progress stays idle until visible on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 1000
          ..hasMore = true;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        final progress = find.byKey(
          const ValueKey<String>('asmr_load_more_progress'),
        );
        for (final element in progress.evaluate()) {
          expect(TickerMode.valuesOf(element).enabled, isFalse);
        }
        expect(tester.binding.hasScheduledFrame, isFalse);
        final list = tester.widget<ScrollView>(
          find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
        );
        list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
        await tester.pump();
        expect(TickerMode.valuesOf(tester.element(progress)).enabled, isTrue);
        expect(tester.binding.hasScheduledFrame, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR search builds only nearby cards and retains them during keyboard resize on $platform',
      (tester) async {
        setTestViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetViewInsets);
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 1000;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        final browseCards = find.byType(
          LibraryLikeMetadataWorkCardContent,
          skipOffstage: false,
        );
        final browseCardCount = browseCards.evaluate().length;
        final loads = controller.categoryLoads;

        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pump();
        await tester.pumpAndSettle();
        tester
            .widget<AppSearchPageScaffold<AsmrCategoryType>>(
              find.byType(AppSearchPageScaffold<AsmrCategoryType>),
            )
            .onSubmitted('Published');
        await tester.pumpAndSettle();
        final results = find.byKey(const ValueKey('asmr_search_collected'));
        final searchCards = find.descendant(
          of: results,
          matching: find.byType(
            LibraryLikeMetadataWorkCardContent,
            skipOffstage: false,
          ),
          skipOffstage: false,
        );
        final columnCount = responsiveLibraryCardColumnCount(
          1280 - LibraryLikeCardMetrics.listHorizontalPadding * 2,
        );
        expect(searchCards, findsWidgets);
        expect(
          searchCards.evaluate().length,
          lessThanOrEqualTo(browseCardCount - columnCount),
          reason: 'Search should build at least one fewer offscreen row.',
        );
        expect(
          find.descendant(
            of: results,
            matching: find.text('Published work', findRichText: true),
          ),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        final originalCard = tester.widget(searchCards.first);
        final originalWidth = tester.getSize(searchCards.first).width;
        for (final bottom in [60.0, 120.0, 180.0, 240.0, 300.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: bottom);
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.widget(searchCards.first), same(originalCard));
        }
        await tester.pumpAndSettle();
        expect(controller.categoryLoads, loads);
        tester.view.physicalSize = const Size(720, 800);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(searchCards.first).width,
          greaterThan(originalWidth),
        );
        controller.publish('Updated after resize');
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: results,
            matching: find.text('Updated after resize', findRichText: true),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR search categories retain content and adopt changed queries on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
        AppSearchPageScaffold<AsmrCategoryType> search() =>
            tester.widget(find.byType(AppSearchPageScaffold<AsmrCategoryType>));
        search().onSubmitted('Published');
        await tester.pumpAndSettle();
        final collected = find.byKey(
          const ValueKey('asmr_search_collected'),
          skipOffstage: false,
        );
        final initialWidget = tester.widget(collected);
        final initialState = tester.state(collected);
        for (var i = 0; i < 3; i++) {
          search().onCategorySelected!(AsmrCategoryType.recommendation);
          await tester.pumpAndSettle();
          search().onCategorySelected!(AsmrCategoryType.collected);
          await tester.pumpAndSettle();
        }
        expect(tester.widget(collected), same(initialWidget));
        expect(tester.state(collected), same(initialState));

        search().onCategorySelected!(AsmrCategoryType.recommendation);
        await tester.pumpAndSettle();
        search().onSubmitted('Newest');
        controller.publish('Newest work');
        await tester.pumpAndSettle();
        final readsBeforeReturn = controller.categoryReads;
        search().onCategorySelected!(AsmrCategoryType.collected);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        expect(controller.lastSearchQuery, 'Newest');
        expect(controller.categoryReads, greaterThan(readsBeforeReturn));
        expect(tester.state(collected), same(initialState));
        expect(tester.widget(collected), isNot(same(initialWidget)));
        expect(find.text('Published work'), findsNothing);
        expect(
          find.descendant(
            of: collected,
            matching: find.textContaining('Newest work', findRichText: true),
          ),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR single-column favorites retain cards through reorder append and collapse on $platform',
      (tester) async {
        setTestViewport(tester, const Size(400, 1000));
        final works = [
          for (var id = 1; id <= 4; id++)
            AsmrWork.fromJson({'id': id, 'title': 'Work $id'}),
        ];
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = works.take(3).toList();
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Work 1'));
        await tester.pumpAndSettle();
        tester
            .widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
              find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
            )
            .onSelected(AsmrCategoryType.favorites);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        Finder card(int id) =>
            find.byKey(ValueKey<String>('asmr-work-source:asmrOne:$id'));
        final retainedCard = tester.element(card(2));
        final favoriteList = find.byKey(
          const PageStorageKey(AsmrCategoryType.favorites),
        );
        Finder favoriteSliver(Type type) =>
            find.descendant(of: favoriteList, matching: find.byType(type));
        expect(favoriteSliver(SliverFixedExtentList), findsOneWidget);

        controller
          ..publishedWorks = [works[2], works[0], works[1], works[3]]
          ..publish('Reordered');
        await tester.pumpAndSettle();
        expect(tester.element(card(2)), same(retainedCard));
        expect(find.text('Work 4'), findsOneWidget);

        controller
          ..publishedWorks = [works[2], works[1], works[3]]
          ..publish('Removed');
        await tester.pump();
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(card(1), findsOneWidget);
        expect(tester.element(card(2)), same(retainedCard));
        expect(
          find.descendant(
            of: favoriteList,
            matching: find.byWidgetPredicate((widget) => widget is SliverList),
          ),
          findsOneWidget,
        );
        expect(favoriteSliver(SliverFixedExtentList), findsNothing);
        final nextTop = tester.getTopLeft(card(2)).dy;
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(card(2)).dy, lessThan(nextTop));
        expect(card(1), findsOneWidget);
        await tester.pumpAndSettle();
        expect(card(1), findsNothing);
        expect(tester.element(card(2)), same(retainedCard));
        expect(favoriteSliver(SliverFixedExtentList), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR visible removals keep their neighbors when earlier offscreen works are removed on $platform',
      (tester) async {
        setTestViewport(tester, const Size(400, 1000));
        final works = [
          for (var id = 1; id <= 40; id++)
            AsmrWork.fromJson({'id': id, 'title': 'Work $id'}),
        ];
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = works;
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Work 1'));
        await tester.pumpAndSettle();
        tester
            .widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
              find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
            )
            .onSelected(AsmrCategoryType.favorites);
        await tester.pumpAndSettle();
        final list = find.byKey(
          const PageStorageKey(AsmrCategoryType.favorites),
        );
        tester.widget<ScrollView>(list).controller!.jumpTo(1800);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();

        Finder card(int id) =>
            find.byKey(ValueKey<String>('asmr-work-source:asmrOne:$id'));
        expect(card(1), findsNothing);
        final viewport = tester.getRect(list);
        final retiring = works.firstWhere((work) {
          final candidate = card(work.id);
          if (candidate.evaluate().isEmpty) return false;
          final center = tester.getCenter(candidate).dy;
          return center > viewport.center.dy && center < viewport.bottom - 100;
        });
        final previous = card(retiring.id - 1);
        final next = card(retiring.id + 1);
        final retiringCard = card(retiring.id);
        expect(previous, findsOneWidget);
        expect(next, findsOneWidget);

        controller
          ..publishedWorks = works
              .where((work) => work.id != 1 && work.id != retiring.id)
              .toList()
          ..publish('Removed offscreen and visible works');
        await tester.pump();
        await tester.pump(interaction.idleDelay);
        await tester.pump();

        expect(
          tester.getTopLeft(retiringCard).dy,
          greaterThan(tester.getTopLeft(previous).dy),
        );
        expect(
          tester.getTopLeft(retiringCard).dy,
          lessThan(tester.getTopLeft(next).dy),
          reason: 'The visible retiring work must stay before its next work.',
        );
        final collapse = tester.widget<SizeTransition>(
          find.ancestor(
            of: retiringCard,
            matching: find.byType(SizeTransition),
          ),
        );
        expect(collapse.sizeFactor.value, greaterThan(0));
        await tester.pumpAndSettle();
        expect(retiringCard, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR repeat switches retain category projections on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices());
        final fixture = AppRuntimeWidgetTestFixture();
        final activeTab = ValueNotifier<int>(0);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        addTearDown(activeTab.dispose);
        await tester.pumpWidget(
          fixture.build(
            pageStack(activeTab),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        final initialReads = controller.categoryReads;
        final originalCard = tester.element(
          find.byKey(const ValueKey<String>('asmr-work-source:asmrOne:1')),
        );
        for (var i = 0; i < 3; i++) {
          activeTab.value = 1;
          await tester.pumpAndSettle();
          activeTab.value = 0;
          await tester.pumpAndSettle();
        }
        expect(controller.categoryReads, initialReads);
        expect(
          tester.element(
            find.byKey(const ValueKey<String>('asmr-work-source:asmrOne:1')),
          ),
          same(originalCard),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR hidden page cancels queued pagination on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..workCount = 30
          ..hasMore = true;
        final fixture = AppRuntimeWidgetTestFixture();
        final activeTab = ValueNotifier<int>(0);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        addTearDown(activeTab.dispose);
        await tester.pumpWidget(
          fixture.build(
            pageStack(activeTab),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        expect(controller.loadMoreCount, 0);
        final motion = Object();
        interaction.beginInteraction(motion);
        setTestViewport(tester, const Size(800, 10000));
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('asmr_load_more_progress')),
          findsOneWidget,
        );
        activeTab.value = 1;
        await tester.pump();
        interaction.cancelInteraction(motion);
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(controller.loadMoreCount, 0);
        activeTab.value = 0;
        await tester.pump();
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(controller.loadMoreCount, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR fast scroll presents appended cards without fading on $platform',
      (tester) async {
        setTestViewport(tester, const Size(450, 800));
        final controller = _PresentationController(createTestAsmrServices())
          ..publishedWorks = immutableList([
            for (var index = 0; index < 4; index++)
              AsmrWork.fromJson({'id': index + 1, 'title': 'Work $index'}),
          ])
          ..hasMore = true
          ..needsRetry = true;
        final fixture = AppRuntimeWidgetTestFixture();
        final snapshots = StreamController<AsmrCategoryViewState?>.broadcast(
          sync: true,
        );
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        addTearDown(snapshots.close);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              // Isolate presentation of an admitted page result from the
              // provider's separate interaction deferral contract.
              asmrCategoryStateProvider.overrideWith(
                (ref, request) => Stream<AsmrCategoryViewState?>.multi((
                  events,
                ) {
                  events.addSync(
                    controller.categoryViewState(request.category),
                  );
                  final subscription = snapshots.stream.listen(events.addSync);
                  events.onCancel = subscription.cancel;
                }),
              ),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Work 0'));
        await tester.pumpAndSettle();
        final cards = find.byType(LibraryLikeMetadataWorkCardContent);
        final mountedCards = cards.evaluate().toSet();
        final listContext = tester.element(
          find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
        );
        FixedScrollMetrics metrics(double pixels) => FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 1000,
          pixels: pixels,
          viewportDimension: 500,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        );
        ScrollStartNotification(
          metrics: metrics(0),
          context: listContext,
        ).dispatch(listContext);
        tester.binding.scheduleFrame();
        await tester.pump(const Duration(milliseconds: 16));
        ScrollUpdateNotification(
          metrics: metrics(200),
          context: listContext,
          scrollDelta: 200,
        ).dispatch(listContext);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          ScrollActivityGate.isFastScrollingWithoutDependencyOf(listContext),
          isTrue,
        );
        controller.publishedWorks = immutableList([
          ...controller.publishedWorks!,
          AsmrWork.fromJson(const {
            'id': 5,
            'title': 'Appended during fast scroll',
          }),
        ]);
        snapshots.add(controller.categoryViewState(AsmrCategoryType.collected));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        final appended = find.byKey(
          const ValueKey<String>('asmr-work-source:asmrOne:5'),
        );
        expect(appended, findsOneWidget);
        expect(tester.widget<FadeTransition>(appended).opacity.value, 1);
        expect(cards.evaluate().toSet(), containsAll(mountedCards));
        expect(
          ScrollActivityGate.isFastScrollingWithoutDependencyOf(listContext),
          isTrue,
        );
        ScrollEndNotification(
          metrics: metrics(200),
          context: listContext,
        ).dispatch(listContext);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ASMR appended card animation pauses while hidden on $platform',
      (tester) async {
        final controller = _PresentationController(createTestAsmrServices())
          ..hasMore = true
          ..needsRetry = true;
        final fixture = AppRuntimeWidgetTestFixture();
        final activeTab = ValueNotifier<int>(0);
        addTearDown(controller.dispose);
        addTearDown(fixture.dispose);
        addTearDown(activeTab.dispose);
        await tester.pumpWidget(
          fixture.build(
            pageStack(activeTab),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await pumpUntilFound(tester, find.text('Published work'));
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        await tester.pumpAndSettle();
        controller.workCount = 2;
        controller.publish('Published work');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final card = find.byKey(
          const ValueKey<String>('asmr-work-source:asmrOne:2'),
          skipOffstage: false,
        );
        final animation = tester.widget<FadeTransition>(card).opacity;
        final beforeHide = animation.value;
        expect(beforeHide, inExclusiveRange(0, 1));
        activeTab.value = 1;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(animation.value, beforeHide);
        activeTab.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(animation.value, greaterThan(beforeHide));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('ASMR category provider defers its initial projection', (
    tester,
  ) async {
    final controller = _PresentationController(createTestAsmrServices())
      ..cacheValid = false;
    final container = ProviderContainer(
      overrides: [asmrLibraryControllerProvider.overrideWithValue(controller)],
    );
    addTearDown(controller.dispose);
    addTearDown(container.dispose);
    final motion = Object();
    interaction.beginInteraction(motion);
    final category = asmrCategoryStateProvider((
      category: AsmrCategoryType.collected,
      searchQuery: '',
      searchSession: false,
    ));
    final categorySubscription = container.listen(category, (_, _) {});
    controller.publish('Latest work');
    await tester.pump();
    expect(controller.categoryReads, 0);
    expect(container.read(category).isLoading, isTrue);

    controller.cacheValid = true;
    interaction.cancelInteraction(motion);
    await tester.pump();
    final state = await container.read(category.future);
    await tester.pump();
    expect(state!.works.single.title, 'Latest work');
    expect(controller.categoryReads, 1);
    categorySubscription.close();
    await tester.pump(const Duration(milliseconds: 1));
  });
}

class _FilterProbeWork extends AsmrWork {
  _FilterProbeWork(this.onRead)
    : super(
        id: 41,
        title: 'No subtitles',
        circleName: '',
        sourceId: '',
        sourceType: '',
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
        voiceActors: const [],
        tags: const [],
      );

  final VoidCallback onRead;

  @override
  bool get hasSubtitle {
    onRead();
    return super.hasSubtitle;
  }
}

class _PresentationController extends AsmrLibraryController {
  _PresentationController(TestAsmrServices services)
    : super(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );

  Object? suggestionsError;
  @override
  Object? get searchSuggestionsError => suggestionsError;
  int suggestionLoads = 0;
  int forcedSuggestionLoads = 0;
  Completer<void>? pendingSuggestionsLoad;
  @override
  Future<void> ensureSearchSuggestions({bool force = false}) async {
    suggestionLoads++;
    if (force) forcedSuggestionLoads++;
    await pendingSuggestionsLoad?.future;
  }

  AsmrSearchSuggestions suggestions = AsmrSearchSuggestions(
    voiceActors: ['Voice Actor'],
    tags: ['Sleep'],
  );
  @override
  AsmrSearchSuggestions get searchSuggestions => suggestions;

  void publishSuggestions(AsmrSearchSuggestions value) {
    suggestions = value;
    notifyListeners();
  }

  String title = 'Published work';
  int revision = 0;
  int categoryReads = 0;
  bool hasMore = false;
  Object? paginationToken;
  ({Object token, int length})? appendedTo;
  bool needsRetry = false;
  int workCount = 1;
  int? combinedTotalCount;
  List<AsmrWork>? publishedWorks;
  List<List<AsmrWork>>? remainingPages;
  int loadMoreCount = 0;
  int refreshCount = 0;
  Object? catalogError;
  String lastSearchQuery = '';
  int searchQueryChanges = 0;
  final searchQueries = <String>[];
  int initializations = 0;
  int categoryLoads = 0;
  final categoryRequestQueries = <String>[];
  final categoryRequestLanguages = <AppLanguage>[];
  int accountRestores = 0;
  int favoriteToggles = 0;
  bool cacheValid = true;
  Completer<void>? pendingInitialization;
  Object? initializationError;
  Completer<void>? pendingCategoryLoad;
  Completer<void>? pendingRefresh;
  bool _refreshing = false;
  AppLanguage _presentationLanguage = AppLanguage.zh;

  int historyCount = 0;

  @override
  void setSearchQuery(String query, AsmrCategoryType category) {
    searchQueryChanges++;
    super.setSearchQuery(query, category);
  }

  @override
  Future<List<MusicTrack>> loadPlayableTracks(AsmrWork work) async => [
    for (final path in ['one', 'two'])
      MusicTrack(
        path: path,
        displayName: path,
        groupKey: 'work-${work.id}',
        groupTitle: work.title,
        groupSubtitle: '',
        isSingle: false,
      ),
  ];

  @override
  Future<void> recordHistory(AsmrWork work) async {
    historyCount++;
  }

  void publish(String value) {
    title = value;
    revision++;
    notifyListeners();
  }

  @override
  bool get initialized => true;

  @override
  bool hasLoadedCategory(AsmrCategoryType category) => cacheValid;

  @override
  AsmrLibraryGlobalViewState get globalViewState => AsmrLibraryGlobalViewState(
    initialized: true,
    visibleCategories: kDefaultVisibleAsmrCategories,
    contentLanguage: AsmrContentLanguage.zh,
    contentLanguagePreference: ContentLanguagePreference.followPage,
    revision: 0,
  );

  @override
  AsmrCategoryViewState categoryViewState(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    categoryReads++;
    if (searchSession) {
      lastSearchQuery = searchQuery;
      if (searchQuery.isNotEmpty) searchQueries.add(searchQuery);
    }
    return AsmrCategoryViewState(
      category: category,
      works:
          publishedWorks ??
          [
            for (var i = 0; cacheValid && i < workCount; i++)
              AsmrWork.fromJson({
                'id': i + 1,
                'title': i == 0 ? title : '$title $i',
              }),
          ],
      isLoading: false,
      isLoadingMore: false,
      isRefreshing: _refreshing,
      isStale: false,
      hasAttemptedLoad: cacheValid,
      hasMore: hasMore,
      needsLoadMoreRetry: needsRetry,
      totalCount: combinedTotalCount ?? publishedWorks?.length ?? workCount,
      hasCombinedTotalCount: combinedTotalCount != null,
      paginationToken: paginationToken,
      appendedTo: appendedTo,
      activeQuery: searchQuery,
      lastError: catalogError,
      operationError: catalogError,
      revision: revision,
    );
  }

  @override
  Future<void> initialize({AsmrContentLanguage? defaultLanguage}) async {
    initializations++;
    if (pendingInitialization case final pending?) await pending.future;
    if (initializationError case final error?) throw error;
  }

  @override
  AppLanguage get pageLanguage => _presentationLanguage;

  @override
  bool setPageLanguage(AppLanguage language) {
    _presentationLanguage = language;
    return false;
  }

  @override
  Future<void> ensureCategoryLoaded(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {
    categoryLoads++;
    categoryRequestQueries.add(searchQuery);
    categoryRequestLanguages.add(pageLanguage);
    final pending = pendingCategoryLoad;
    if (pending != null) await pending.future;
    if (!cacheValid) {
      cacheValid = true;
      notifyListeners();
    }
  }

  @override
  Future<void> loadMoreCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
    Object? expectedPaginationToken,
  }) async {
    loadMoreCount++;
    final pages = remainingPages;
    if (pages != null && pages.isNotEmpty) {
      if (paginationToken case final token?) {
        appendedTo = (token: token, length: publishedWorks?.length ?? 0);
        paginationToken = Object();
      }
      publishedWorks = immutableList([
        ...?publishedWorks,
        ...pages.removeAt(0),
      ]);
    }
    hasMore = pages?.isNotEmpty ?? false;
    revision++;
    notifyListeners();
  }

  @override
  Future<void> refreshCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {
    refreshCount++;
    _refreshing = true;
    notifyListeners();
    if (pendingRefresh case final pending?) await pending.future;
    catalogError = null;
    _refreshing = false;
    revision++;
    notifyListeners();
  }

  @override
  Future<void> restoreAsmrAccountSession({bool force = false}) async {
    accountRestores++;
  }

  @override
  Future<void> syncAsmrAccount({bool force = false}) async {}

  @override
  Future<void> toggleFavorite(AsmrWork work) async {
    favoriteToggles++;
  }

  @override
  Future<void> setFavorites(
    List<AsmrWork> works, {
    required bool favorite,
  }) async {
    favoriteToggles++;
  }
}
