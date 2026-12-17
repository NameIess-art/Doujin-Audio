import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/immutable_collections.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/cover_image_resolution.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/core/widgets/duration_overlay.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_tab.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_work_detail_sheet.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart' show PlaybackSession;
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  for (final reduceMotion in [false, true]) {
    testWidgets(
      'ASMR appended page fades once from its data commit, reduce motion $reduceMotion',
      (tester) async {
        final halfFadeDuration = kAppFadeDuration ~/ 2;
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.resetForTest();
        addTearDown(coordinator.resetForTest);
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        setTestViewport(tester, const Size(600, 800));
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        final activeTab = ValueNotifier(0);
        addTearDown(activeTab.dispose);
        final oldWork = _work(id: 1, title: 'Loaded work');
        final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
          oldWork,
        ]);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          fixture.build(
            MediaQuery(
              data: MediaQueryData(disableAnimations: reduceMotion),
              child: AsmrTab(activeTabIndexListenable: activeTab),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('收听状态'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(coordinator.idleDelay);
        await tester.pump();
        expect(coordinator.isInteracting, false);
        controller.hasMore = true;
        controller.updateFavorites([oldWork]);
        await tester.pump();
        await tester.pump();
        await tester.pump(kAppFadeDuration);
        await tester.pump();

        final footer = find.byKey(
          const ValueKey<String>('asmr_load_more_footer'),
        );
        final footerState = tester.state(footer);
        final oldCard = find.byKey(
          ValueKey<String>('asmr-work-${_work(id: 1).workKey}'),
        );
        final oldCardElement = tester.element(oldCard);
        final progress = find.byKey(
          const ValueKey<String>('asmr_load_more_progress'),
          skipOffstage: false,
        );
        double footerOpacity() => tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: progress,
                    matching: find.byType(FadeTransition, skipOffstage: false),
                  )
                  .first,
            )
            .opacity
            .value;
        expect(progress, findsOneWidget);
        expect(footerOpacity(), 1);
        final finalWork = _work(id: 0, title: 'Final pagination work');
        controller.hasMore = false;
        controller.updateFavorites([oldWork, finalWork]);
        await tester.pump();
        await tester.pump();
        expect(tester.state(footer), same(footerState));
        expect(tester.element(oldCard), same(oldCardElement));
        if (reduceMotion) {
          expect(progress, findsNothing);
        } else {
          expect(footerOpacity(), 1);
          await tester.pump(halfFadeDuration);
          expect(
            footerOpacity(),
            closeTo(Curves.easeInOutCubic.transform(0.5), 0.01),
          );
          await tester.pump(halfFadeDuration);
          expect(footerOpacity(), closeTo(0, 0.000001));
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pump();
          expect(progress, findsNothing);
        }
        controller.hasMore = true;
        controller.updateFavorites([oldWork, finalWork]);
        await tester.pump();
        await tester.pump();

        double opacityFor(int id) => tester
            .widget<FadeTransition>(
              find.byKey(
                ValueKey<String>('asmr-work-${_work(id: id).workKey}'),
              ),
            )
            .opacity
            .value;

        final nextPage = [
          oldWork,
          finalWork,
          for (var id = 2; id <= 35; id++)
            _work(id: id, title: 'New page work $id'),
        ];
        controller.updateFavorites(nextPage);
        await tester.pump();
        await tester.pump();
        expect(opacityFor(1), 1);
        expect(opacityFor(2), reduceMotion ? 1 : 0);
        expect(tester.element(oldCard), same(oldCardElement));
        await tester.pump(halfFadeDuration);
        expect(opacityFor(1), 1);
        expect(
          opacityFor(2),
          closeTo(
            reduceMotion ? 1 : Curves.easeInOutCubic.transform(0.5),
            0.01,
          ),
        );
        controller.updateFavorites([
          ...nextPage,
          _work(id: 36, title: 'Next batch work'),
        ]);
        await tester.pump();
        await tester.pump();
        expect(
          opacityFor(2),
          closeTo(
            reduceMotion ? 1 : Curves.easeInOutCubic.transform(0.5),
            0.01,
          ),
        );
        await tester.pump(halfFadeDuration);
        await tester.pump();
        expect(opacityFor(2), 1);

        final list = tester.widget<ScrollView>(find.byType(CustomScrollView));
        list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
        await tester.pump();
        expect(opacityFor(35), 1);
        expect(
          opacityFor(36),
          closeTo(
            reduceMotion ? 1 : Curves.easeInOutCubic.transform(0.5),
            0.01,
          ),
        );
        await tester.pump(halfFadeDuration);
        await tester.pump();
        expect(opacityFor(36), 1);
        list.controller!.jumpTo(0);
        await tester.pump();
        expect(opacityFor(2), 1);
        await tester.pump(const Duration(milliseconds: 400));
        activeTab.value = 1;
        await tester.pump();
        controller.updateFavorites([
          ...controller.favoriteWorks,
          _work(id: 37, title: 'Loaded while inactive'),
        ]);
        await tester.pump(const Duration(milliseconds: 400));
        activeTab.value = 0;
        await tester.pump();
        await tester.pump();
        expect(opacityFor(2), 1);
        final restoredList = tester.widget<ScrollView>(
          find.byType(CustomScrollView),
        );
        restoredList.controller!.jumpTo(
          restoredList.controller!.position.maxScrollExtent,
        );
        await tester.pump();
        expect(opacityFor(37), 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'ASMR tab loads covers nearest the viewport focus before cached offscreen cards',
    (tester) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      setTestViewport(tester, const Size(600, 800));
      final cache = _RecordingTabCoverCache();
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
      );
      addTearDown(fixture.dispose);
      addTearDown(cache.releaseAll);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
        for (var id = 1; id <= 30; id++)
          _work(
            id: id,
            title: 'Favorite $id',
            coverUrl: 'https://example.com/cover-$id.png',
          ),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final categoryTransition = Object();
      coordinator.beginInteraction(
        categoryTransition,
        deferVisualUpdates: true,
      );
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      expect(cache.started, isEmpty);
      coordinator.cancelInteraction(categoryTransition);
      await tester.pump(coordinator.idleDelay);
      await tester.pumpAndSettle();

      List<String> nearestVisibleCovers({Set<String> excluded = const {}}) {
        final viewport = tester.getRect(find.byType(CustomScrollView));
        final covers = find.byType(AsyncRemoteCoverImage).evaluate().where((
          element,
        ) {
          final widget = element.widget as AsyncRemoteCoverImage;
          return !excluded.contains(widget.url) &&
              tester.getRect(find.byWidget(widget)).overlaps(viewport);
        }).toList();
        covers.sort((left, right) {
          final leftRect = tester.getRect(find.byWidget(left.widget));
          final rightRect = tester.getRect(find.byWidget(right.widget));
          return (leftRect.center - viewport.center).distance.compareTo(
            (rightRect.center - viewport.center).distance,
          );
        });
        expect(covers, isNotEmpty);
        return covers
            .map((element) => (element.widget as AsyncRemoteCoverImage).url)
            .toList();
      }

      final concurrentLoads = defaultTargetPlatform == TargetPlatform.windows
          ? 4
          : 1;
      final initialCovers = nearestVisibleCovers()
          .take(concurrentLoads)
          .toList();
      final firstFocus = initialCovers.first;
      expect(
        firstFocus,
        isNot(
          tester
              .widget<AsyncRemoteCoverImage>(
                find.byType(AsyncRemoteCoverImage).first,
              )
              .url,
        ),
      );
      expect(cache.started.take(initialCovers.length).toList(), initialCovers);

      final list = tester.widget<ScrollView>(find.byType(CustomScrollView));
      list.controller!.jumpTo(600);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      final nextFocus = nearestVisibleCovers(
        excluded: initialCovers.toSet(),
      ).first;
      expect(nextFocus, isNot(firstFocus));
      cache.pending[firstFocus]!.complete(null);
      await tester.pump();
      await tester.pump();
      expect(cache.started, containsAll([...initialCovers, nextFocus]));
      expect(
        cache.started.indexOf(nextFocus),
        greaterThan(cache.started.indexOf(firstFocus)),
      );

      cache.releaseAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  for (final mainCoverAvailable in [true, false]) {
    testWidgets(
      'ASMR detail keeps cached list artwork across different cover URLs, main available=$mainCoverAvailable',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('asmr_cover_variants_'),
        ))!;
        final files = (await tester.runAsync(() async {
          final source = File('assets/icons/app_mark_light.png');
          return [
            await source.copy('${directory.path}/thumbnail.png'),
            await source.copy('${directory.path}/main.png'),
          ];
        }))!;
        addTearDown(() async {
          releaseRetainedCoverImages();
          PaintingBinding.instance.imageCache
            ..clear()
            ..clearLiveImages();
          await directory.delete(recursive: true);
        });
        const thumbnailUrl = 'https://example.com/thumbnail.png';
        const mainUrl = 'https://example.com/main.png';
        final mainCover = Completer<String?>();
        final requests = <String>[];
        final cache = CoverArtworkCacheService(
          libraryService: LibraryService(),
          remoteCoverDownloader: (url) async {
            requests.add(url);
            return url == thumbnailUrl ? files.first.path : mainCover.future;
          },
        );
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: cache,
        );
        addTearDown(fixture.dispose);
        addTearDown(() {
          if (!mainCover.isCompleted) mainCover.complete(null);
        });
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        final work = _work(thumbnailUrl: thumbnailUrl, mainCoverUrl: mainUrl);
        final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
          work,
        ]);
        addTearDown(controller.dispose);
        await tester.runAsync(() => cache.futureForRemoteCover(thumbnailUrl));
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();
        final card = find.byType(AsyncRemoteCoverImage).first;
        final width = tester.widget<AsyncRemoteCoverImage>(card).cacheWidth;
        final cardFrames = find.descendant(
          of: card,
          matching: find.byType(RawImage),
        );
        for (var tick = 0; tick < 100; tick++) {
          if (tester
              .widgetList<RawImage>(cardFrames)
              .any((frame) => frame.image?.width == width)) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        final thumbnail = tester
            .widgetList<RawImage>(cardFrames)
            .firstWhere((frame) => frame.image?.width == width)
            .image!
            .clone();
        addTearDown(thumbnail.dispose);
        unawaited(showAsmrWorkDetailSheet(tester.element(card), work));
        final detail = find.descendant(
          of: find.byType(WorkDetailPage, skipOffstage: false),
          matching: find.byType(AsyncRemoteCoverImage, skipOffstage: false),
          skipOffstage: false,
        );
        for (var frame = 0; frame < 12 && detail.evaluate().isEmpty; frame++) {
          await tester.pump();
        }
        final detailFrames = find.descendant(
          of: detail,
          matching: find.byType(RawImage, skipOffstage: false),
          skipOffstage: false,
        );
        bool hasThumbnail() => tester
            .widgetList<RawImage>(detailFrames)
            .any((frame) => frame.image?.isCloneOf(thumbnail) ?? false);
        expect(
          hasThumbnail(),
          isTrue,
          reason: 'The route must reuse the list pixels before any new decode',
        );
        await pumpUntilFound(tester, find.byType(WorkDetailPage));
        await pumpUntilNotFound(
          tester,
          find.byKey(const ValueKey('work_detail_entries_skeleton')),
        );
        // The main download deliberately remains in flight during this check.
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump();
        expect(requests, [thumbnailUrl, mainUrl]);
        expect(hasThumbnail(), isTrue);
        mainCover.complete(mainCoverAvailable ? files.last.path : null);
        for (var tick = 0; tick < 100; tick++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (mainCoverAvailable && !hasThumbnail()) break;
          if (!mainCoverAvailable && tick == 5) break;
        }
        expect(hasThumbnail(), !mainCoverAvailable);
        if (mainCoverAvailable) {
          final mainProvider = resizeFileImageIfNeeded(
            path: files.last.path,
            cacheWidth: tester.widget<AsyncRemoteCoverImage>(detail).cacheWidth,
            useDefaultCacheWidth: false,
          );
          final fullImage = find.descendant(
            of: detail,
            matching: find.byWidgetPredicate(
              (widget) => widget is Image && widget.image == mainProvider,
            ),
          );
          final fullFrame = find.descendant(
            of: fullImage,
            matching: find.byType(RawImage),
          );
          final mainPixels = tester.widget<RawImage>(fullFrame).image!.clone();
          addTearDown(mainPixels.dispose);
          Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump(const Duration(milliseconds: 200));
          unawaited(showAsmrWorkDetailSheet(tester.element(card), work));
          for (
            var frame = 0;
            frame < 12 && detail.evaluate().isEmpty;
            frame++
          ) {
            await tester.pump();
          }
          expect(
            tester.widget<RawImage>(fullFrame).image!.isCloneOf(mainPixels),
            isTrue,
            reason: 'Returning must reuse the cached main image immediately',
          );
        }
        expect(requests, [thumbnailUrl, mainUrl]);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  for (final resolution in CoverImageResolution.values) {
    testWidgets(
      'ASMR and playback detail reuse warmed covers on entry at ${resolution.name}',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize =
            defaultTargetPlatform == TargetPlatform.windows
            ? const Size(2560, 1600)
            : const Size(1000, 1800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('shared_asmr_cover_'),
        ))!;
        final cover = File(
          '${directory.path}${Platform.pathSeparator}cover.png',
        );
        await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawColor(Colors.blue, ui.BlendMode.src);
          final picture = recorder.endRecording();
          final image = await picture.toImage(600, 450);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await cover.writeAsBytes(bytes.buffer.asUint8List());
          image.dispose();
          picture.dispose();
        });
        addTearDown(() async {
          releaseRetainedCoverImages();
          PaintingBinding.instance.imageCache
            ..clear()
            ..clearLiveImages();
          await directory.delete(recursive: true);
        });
        var downloads = 0;
        final cache = CoverArtworkCacheService(
          libraryService: LibraryService(),
          remoteCoverDownloader: (_) async {
            downloads++;
            return cover.path;
          },
        );
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: cache,
          configureSettingsRepository: (settings) {
            settings.coverImageResolution = resolution;
            settings.syncSlice();
          },
        );
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        const url = 'https://example.com/asmr-cover.png';
        final work = _work(coverUrl: ' $url ', mainCoverUrl: ' ');
        final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
          work,
        ]);
        addTearDown(controller.dispose);
        await tester.runAsync(() => cache.futureForRemoteCover(url));

        Future<Object> imageKey(Finder surface) => tester
            .widget<RetryingImage>(
              find
                  .descendant(of: surface, matching: find.byType(RetryingImage))
                  .first,
            )
            .imageProviderBuilder()
            .obtainKey(ImageConfiguration.empty);

        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();
        final cardArtwork = tester.widget<AsyncRemoteCoverImage>(
          find.byType(AsyncRemoteCoverImage).first,
        );
        expect(cardArtwork.cacheWidth, 256);
        await tester.pumpWidget(const SizedBox.shrink());
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        final interaction = Object();
        addTearDown(() {
          UiInteractionCoordinator.instance.cancelNavigation(interaction);
        });
        UiInteractionCoordinator.instance.beginNavigation(interaction);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 200,
              height: 150,
              child: ScrollActivityGate(
                idleDelay: const Duration(seconds: 2),
                child: ListView.builder(
                  controller: scrollController,
                  itemExtent: 150,
                  itemCount: 100,
                  itemBuilder: (_, index) =>
                      index == 0 ? cardArtwork : const SizedBox.shrink(),
                ),
              ),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pump();
        final card = find.byType(AsyncRemoteCoverImage).first;
        expect(
          tester.widget<AsyncRemoteCoverImage>(card).initialPath,
          cover.path,
        );
        final cardKey = await imageKey(card);
        final coverProvider = resizeFileImageIfNeeded(
          path: cover.path,
          cacheWidth: cardArtwork.cacheWidth,
          useDefaultCacheWidth: false,
        );
        final coverImage = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (widget) => widget is Image && widget.image == coverProvider,
          ),
        );
        final decodedCover = find.descendant(
          of: coverImage,
          // The loading artwork has its own Image/RawImage. Wait for the cover
          // provider's pixels, rather than the brand icon in its placeholder.
          matching: find.byElementPredicate((element) {
            if (element.widget is! RawImage) return false;
            Image? owner;
            element.visitAncestorElements((ancestor) {
              if (ancestor.widget is! Image) return true;
              owner = ancestor.widget as Image;
              return false;
            });
            return owner?.image == coverProvider;
          }),
        );
        expect(coverImage, findsNothing);
        expect(
          PaintingBinding.instance.imageCache.statusForKey(cardKey).tracked,
          isFalse,
        );
        UiInteractionCoordinator.instance.cancelNavigation(interaction);
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(ListView)),
        );
        await gesture.moveBy(const Offset(0, -40));
        await tester.pump();
        for (var tick = 0; tick < 100; tick++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          final images = tester.widgetList<RawImage>(decodedCover);
          if (images.any((image) => image.image != null)) break;
        }
        expect(tester.widget<RawImage>(decodedCover).image, isNotNull);
        expect(UiInteractionCoordinator.instance.isInteracting, isTrue);
        await gesture.up();
        await tester.pumpAndSettle();
        final warmedImage = tester
            .widget<RawImage>(decodedCover)
            .image!
            .clone();
        addTearDown(warmedImage.dispose);
        final originalElement = tester.element(card);
        scrollController.jumpTo(7500);
        await tester.pump();
        expect(originalElement.mounted, isFalse);
        expect(find.byType(AsyncRemoteCoverImage), findsNothing);
        expect(
          PaintingBinding.instance.imageCache.statusForKey(cardKey).keepAlive,
          isTrue,
        );
        UiInteractionCoordinator.instance.beginNavigation(interaction);
        scrollController.jumpTo(0);
        await tester.pump();
        expect(tester.widget<RawImage>(decodedCover).image, isNotNull);
        expect(
          tester.widget<RawImage>(decodedCover).image!.isCloneOf(warmedImage),
          isTrue,
        );
        UiInteractionCoordinator.instance.cancelNavigation(interaction);
        expect(
          cardKey,
          await resizeFileImageIfNeeded(
            path: cover.path,
            cacheWidth: cardArtwork.cacheWidth,
            useDefaultCacheWidth: false,
          ).obtainKey(ImageConfiguration.empty),
        );

        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();

        unawaited(
          showAsmrWorkDetailSheet(tester.element(find.byType(AsmrTab)), work),
        );
        final detail = find.descendant(
          of: find.byType(WorkDetailPage, skipOffstage: false),
          matching: find.byType(AsyncRemoteCoverImage, skipOffstage: false),
          skipOffstage: false,
        );
        // Dispatch and route preparation need separate frames, without elapsed
        // animation time or an opportunity for a new file decode to complete.
        for (var frame = 0; frame < 12 && detail.evaluate().isEmpty; frame++) {
          await tester.pump();
        }
        expect(detail, findsOneWidget);
        final detailFrames = find.descendant(
          of: detail,
          matching: find.byType(RawImage, skipOffstage: false),
          skipOffstage: false,
        );
        expect(
          tester.widget<RawImage>(detailFrames).image!.isCloneOf(warmedImage),
          isTrue,
        );
        expect(
          find.descendant(
            of: detail,
            matching: find.byType(CoverLoadingArtwork),
          ),
          findsNothing,
        );
        await pumpUntilFound(tester, find.byType(WorkDetailPage));
        await pumpUntilNotFound(
          tester,
          find.byKey(const ValueKey('work_detail_entries_skeleton')),
        );
        await tester.pumpAndSettle();
        final expectedDetailWidth =
            resolution == CoverImageResolution.memorySaver ? 300 : 600;
        for (var tick = 0; tick < 100; tick++) {
          if ((tester.widget<RawImage>(detailFrames).image?.width ?? 0) >=
              expectedDetailWidth) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(
          tester.widget<RawImage>(detailFrames).image!.width,
          greaterThanOrEqualTo(expectedDetailWidth),
        );
        final detailImage = tester
            .widget<RawImage>(detailFrames)
            .image!
            .clone();
        addTearDown(detailImage.dispose);
        expect(detail, findsOneWidget);
        expect(
          tester.widget<AsyncRemoteCoverImage>(detail).initialPath,
          cover.path,
        );
        final detailKey = await imageKey(detail);
        expect(detailKey, isNot(cardKey));
        expect(
          tester.widget<AsyncRemoteCoverImage>(detail).cacheWidth,
          coverCacheWidthForResolution(resolution),
        );
        Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
        await tester.pumpAndSettle();

        final track =
            testMusicTrack(
              name: work.title,
              path: 'https://example.com/track.mp3',
              groupKey: 'asmr:${work.id}',
              groupTitle: work.title,
            ).copyWith(
              remoteCoverUrl: work.preferredCoverUrl,
              remoteMetadataKind: 'asmr.one',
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
        final playbackCover = fixture.runtimeGraph.library
            .playbackCoverPathFutureForTrack(track);
        var playbackCoverReady = false;
        unawaited(playbackCover.then((_) => playbackCoverReady = true));
        // Page lookups started in the fake clock zone. Deliver disk events in
        // runAsync, then pump their continuations before awaiting shared work.
        for (var tick = 0; tick < 100 && !playbackCoverReady; tick++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(playbackCoverReady, isTrue);
        expect(await playbackCover, cover.path);
        await tester.pumpWidget(
          fixture.build(
            const PlaylistTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final playlistCover = find.byType(AsyncLocalCoverImage).first;
        expect(
          tester.widget<AsyncLocalCoverImage>(playlistCover).initialPath,
          cover.path,
        );
        expect(
          tester.widget<AsyncLocalCoverImage>(playlistCover).cacheWidth,
          128,
        );
        expect(await imageKey(playlistCover), isNot(cardKey));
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
        await tester.pumpAndSettle();
        expect(
          await imageKey(find.byKey(ValueKey<String>('artwork_${session.id}'))),
          detailKey,
        );
        Navigator.of(
          tester.element(find.byKey(ValueKey<String>('artwork_${session.id}'))),
        ).pop();
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          fixture.build(
            ActiveSessionCarousel(
              sessions: [PlaybackSessionSnapshot.fromRuntime(session)],
              onOpenSession: (_, _) {},
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        for (
          var tick = 0;
          tick < 100 &&
              PaintingBinding.instance.imageCache.pendingImageCount > 0;
          tick++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(PaintingBinding.instance.imageCache.pendingImageCount, 0);
        final carouselCover = find.byType(AsyncLocalCoverImage).first;
        final carouselArtwork = tester.widget<AsyncLocalCoverImage>(
          carouselCover,
        );
        final thumbnailWidth = coverThumbnailCacheWidth(
          logicalWidth: tester.getSize(carouselCover).width,
          devicePixelRatio: tester.view.devicePixelRatio,
          resolution: resolution,
        );
        expect(carouselArtwork.initialPath, cover.path);
        expect(carouselArtwork.cacheWidth, thumbnailWidth);
        expect(carouselArtwork.useDefaultCacheWidth, isFalse);
        expect(
          await imageKey(carouselCover),
          await resizeFileImageIfNeeded(
            path: cover.path,
            cacheWidth: thumbnailWidth,
            useDefaultCacheWidth: false,
          ).obtainKey(ImageConfiguration.empty),
        );
        expect(downloads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'ASMR category switching keeps scroll offset and cached empty results',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
        for (var id = 1; id <= 30; id++) _work(id: id, title: 'Favorite $id'),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      final originalList = tester.widget<ScrollView>(
        find.byType(CustomScrollView),
      );
      final scrollController = originalList.controller!;
      scrollController.jumpTo(400);
      await tester.pump();
      await tester.tap(find.text('推荐'));
      await tester.pump();
      expect(find.byType(CustomScrollView), findsNWidgets(2));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScrollView), findsOneWidget);
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ScrollView>(find.byType(CustomScrollView)).controller,
        same(scrollController),
      );
      expect(scrollController.offset, closeTo(400, 1));
      expect(controller.refreshRequests, isEmpty);
    },
  );

  testWidgets('hidden ASMR tab waits until visible to refresh its language', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    await fixture.languageProvider.setLanguage(AppLanguage.zh);
    final activeTab = ValueNotifier<int>(1);
    addTearDown(activeTab.dispose);
    final controller = _LoadedTabAsmrController(createTestAsmrServices(), []);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      fixture.build(
        AsmrTab(tabIndex: 2, activeTabIndexListenable: activeTab),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await fixture.languageProvider.setLanguage(AppLanguage.en);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.refreshRequests, isEmpty);
    expect(controller.pageLanguage, AppLanguage.zh);
    expect(controller.ensureLanguages, isEmpty);
    activeTab.value = 2;
    await tester.pumpAndSettle();
    expect(controller.pageLanguage, AppLanguage.en);
    expect(controller.refreshRequests, isEmpty);
    expect(controller.ensureLanguages, contains(AppLanguage.en));
  });

  testWidgets(
    'ASMR search reopens empty at the top without resetting the root',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final controller = _LoadedTabAsmrController(createTestAsmrServices(), [
        for (var id = 1; id <= 30; id++)
          _work(id: id, title: 'Shared work $id'),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      final rootScroll = tester
          .widget<ScrollView>(
            find.byKey(const PageStorageKey(AsmrCategoryType.favorites)),
          )
          .controller!;
      rootScroll.jumpTo(320);
      await tester.pump();
      final rootLoads = controller.ensureLanguages.length;
      await tester.tap(
        find.byKey(const ValueKey<String>('asmr_search_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('asmr_search_suggestions')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('asmr_search_favorites')), findsNothing);
      expect(controller.ensureLanguages, hasLength(rootLoads));
      Future<void> query(String value) async {
        final summary = find.byKey(
          const ValueKey('app_search_element_summary'),
        );
        if (summary.evaluate().isNotEmpty) {
          await tester.tap(summary);
          await tester.pump();
        }
        await tester.enterText(find.byType(TextField), value);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump(const Duration(milliseconds: 260));
        // Scroll idle timers can outlive the last scheduled animation frame.
        // Wait for the new request's published cards before reading its offset.
        await pumpUntilFound(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey<String>('asmr_search_favorites')),
            matching: find.byKey(
              ValueKey<String>('asmr-work-${_work(id: 1).workKey}'),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await query('shared');
      final searchScroll = tester
          .widget<ScrollView>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('asmr_search_favorites')),
              matching: find.byKey(
                const PageStorageKey(AsmrCategoryType.favorites),
              ),
            ),
          )
          .controller!;
      searchScroll.jumpTo(480);
      await tester.pump();
      await query('work');
      expect(searchScroll.offset, closeTo(0, 1));
      searchScroll.jumpTo(760);
      await tester.pump();
      await query('shared');
      expect(searchScroll.offset, closeTo(0, 1));
      await query('work');
      expect(searchScroll.offset, closeTo(0, 1));
      Navigator.of(tester.element(find.byType(AsmrSearchPage))).pop();
      await tester.pumpAndSettle();
      expect(rootScroll.offset, closeTo(320, 1));
      expect(controller.refreshRequests, isEmpty);
      // Resuming the root rechecks its cached category once. Opening another
      // empty search page must reuse that category without a further request.
      expect(controller.ensureLanguages, hasLength(rootLoads + 1));
      final resumedRootLoads = controller.ensureLanguages.length;
      await tester.tap(
        find.byKey(const ValueKey<String>('asmr_search_button')),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.byKey(const ValueKey('asmr_search_favorites')), findsNothing);
      final reopenedScroll = tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey('asmr_search_suggestions')),
          )
          .controller!;
      expect(reopenedScroll.offset, 0);
      expect(controller.ensureLanguages, hasLength(resumedRootLoads));
    },
  );

  testWidgets(
    'Work metadata uses a compact context menu and copies exact values',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      // The fixture's MaterialApp uses the default English locale.
      await fixture.languageProvider.setLanguage(AppLanguage.en);
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        fixture.build(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAsmrWorkDetailSheet(
                context,
                _work(voiceActors: const ['Voice A'], tags: const ['Tag A']),
              ),
              child: const Text('Open detail'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open detail'));
      await pumpUntilFound(tester, find.byType(WorkDetailPage));
      await pumpUntilNotFound(
        tester,
        find.byKey(const ValueKey('work_detail_entries_skeleton')),
      );
      await pumpAndSettleWithAsync(tester);
      final text = find.text('Test circle');
      await tester.ensureVisible(text);
      await tester.tap(text);
      expect(copied, ['Test circle']);
      final i18n = fixture.languageProvider;
      for (final (key, value) in const [
        ('work_detail_title_copy', 'Test work'),
        ('work_detail_rj_copy', 'RJ000123'),
        ('work_detail_circle_copy', 'Test circle'),
        ('work_detail_voice_actor_Voice A', 'Voice A'),
        ('work_detail_tag_#Tag A', 'Tag A'),
      ]) {
        final element = find.byKey(ValueKey<String>(key));
        await tester.ensureVisible(element);
        await tester.pumpAndSettle();
        final previousCopies = copied.length;
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            element,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
        } else {
          await tester.longPress(element);
        }
        await tester.pumpAndSettle();
        expect(copied, hasLength(previousCopies));
        expect(find.byType(AppBottomSheetHeader), findsNothing);
        expect(find.text(i18n.tr('element_online_search')), findsOneWidget);
        expect(find.text(i18n.tr('element_local_search')), findsOneWidget);
        await tester.tap(find.text(i18n.tr('element_copy')));
        await tester.pumpAndSettle();
        expect(copied, hasLength(previousCopies + 1));
        expect(copied.last, value);
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets('WorkDetailPage renders ASMR work detail header and actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    await tester.pumpWidget(
      fixture.build(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAsmrWorkDetailSheet(context, _work()),
            child: const Text('Open detail'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open detail'));
    await pumpUntilFound(tester, find.byType(WorkDetailPage));
    await pumpUntilNotFound(
      tester,
      find.byKey(const ValueKey('work_detail_entries_skeleton')),
    );
    await pumpAndSettleWithAsync(tester);

    expect(
      find.byKey(const ValueKey<String>('asmr_work_detail_download')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('work_review_status_marked')),
      findsOneWidget,
    );
    expect(find.text('Test work'), findsOneWidget);
    expect(find.text('RJ000123'), findsOneWidget);
    expect(find.text('Test circle'), findsOneWidget);
  });

  testWidgets('work metadata capsules copy their values on tap', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      fixture.build(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAsmrWorkDetailSheet(
              context,
              _work(
                voiceActors: const <String>['Voice A'],
                tags: const <String>['Tag A'],
              ),
            ),
            child: const Text('Open detail'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open detail'));
    await pumpUntilFound(tester, find.byType(WorkDetailPage));
    await pumpUntilNotFound(
      tester,
      find.byKey(const ValueKey('work_detail_entries_skeleton')),
    );
    await pumpAndSettleWithAsync(tester);

    final voiceActor = find.byKey(
      const ValueKey<String>('work_detail_voice_actor_Voice A'),
    );
    expect(voiceActor, findsOneWidget);
    final tag = find.byKey(const ValueKey<String>('work_detail_tag_#Tag A'));
    expect(tag, findsOneWidget);
    expect(tester.getSize(voiceActor).height, tester.getSize(tag).height);
    for (final key in <String>[
      'work_detail_voice_actor_edge_fade',
      'work_detail_tag_edge_fade',
    ]) {
      final fade = find.byKey(ValueKey<String>(key));
      expect(fade, findsOneWidget);
      final mask = tester.widget<ShaderMask>(
        find.descendant(
          of: fade,
          matching: find.byWidgetPredicate((w) => w is ShaderMask),
        ),
      );
      expect(mask.blendMode, BlendMode.dstIn);
      final shader = mask.shaderCallback(const Rect.fromLTWH(0, 0, 320, 28));
      expect(shader, isA<Shader>());
    }
    for (final key in <String>[
      'work_detail_voice_actor_edge_fade',
      'work_detail_tag_edge_fade',
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
    }
    await tester.tap(voiceActor);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('work_detail_rj_copy')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('work_detail_circle_copy')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('work_detail_title_copy')),
    );
    await tester.pump();

    expect(copied, const <String>[
      'Voice A',
      'RJ000123',
      'Test circle',
      'Test work',
    ]);
  });

  setUp(UiInteractionCoordinator.instance.resetForTest);
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  for (final count in <int>[100, 1000, 5000]) {
    testWidgets(
      'selection and updated rows stay visible for $count ASMR works',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        final controller = _TestFavoritesAsmrLibraryController(
          createTestAsmrServices(),
          const [],
        );
        controller.favoriteWorks = immutableList(
          List.generate(
            count,
            (index) => _work(
              id: index,
              title: 'Work $index',
              duration: index == 0 ? const Duration(minutes: 3) : Duration.zero,
            ),
          ),
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();
        await tester.longPress(find.text('Work 0'));
        await tester.pump();
        final badge = find.byKey(
          ValueKey('asmr_selection_indicator_${_work(id: 0).workKey}'),
        );
        expect(badge, findsOneWidget);
        final workCode = _work(id: 0).workCode;
        final row = find.byKey(ValueKey('asmr-work-${_work(id: 0).workKey}'));
        final circle = find.descendant(
          of: row,
          matching: find.text('Test circle'),
        );
        final code = find.descendant(
          of: row,
          matching: find.text(workCode, findRichText: true),
        );
        expect(
          tester.getCenter(code).dx,
          greaterThan(tester.getCenter(circle).dx),
        );
        expect(
          tester.getTopLeft(code).dy,
          closeTo(tester.getTopLeft(circle).dy, 0.01),
        );
        final duration = find.descendant(
          of: row,
          matching: find.byType(DurationOverlay),
        );
        final durationPosition = tester.widget<Positioned>(
          find.ancestor(of: duration, matching: find.byType(Positioned)).first,
        );
        expect(durationPosition.left, 4);
        expect(durationPosition.bottom, 4);
        final badgePosition = tester.widget<Positioned>(
          find.ancestor(of: badge, matching: find.byType(Positioned)).first,
        );
        expect(badgePosition.right, -2);
        expect(badgePosition.bottom, -2);
        final badgeFade = find
            .ancestor(of: badge, matching: find.byType(FadeTransition))
            .first;
        expect(tester.widget<FadeTransition>(badgeFade).opacity.value, 0);
        await tester.pumpAndSettle();

        expect(find.bySemanticsLabel('已选择 1 项'), findsOneWidget);
        final selectedSurface = tester.widget<Material>(
          find
              .ancestor(
                of: find.text('Work 0'),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(selectedSurface.color, Colors.transparent);
        await tester.tap(find.text('Work 1'));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('已选择 2 项'), findsOneWidget);
        expect(find.text('Work 0'), findsOneWidget);
        expect(find.text('Work 1'), findsOneWidget);
        expect(find.text('Work ${count - 1}'), findsNothing);

        final mountedCardCount = find
            .byType(SwipeRevealCard, skipOffstage: false)
            .evaluate()
            .length;
        controller.updateFavorites(<AsmrWork>[
          _work(id: count, title: 'New work'),
        ]);
        await tester.pump();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pump();
        final retiringRows = tester.widget<SliverList>(
          find.descendant(
            of: find.byKey(const PageStorageKey(AsmrCategoryType.favorites)),
            matching: find.byWidgetPredicate((widget) => widget is SliverList),
          ),
        );
        expect(
          (retiringRows.delegate as SliverChildBuilderDelegate).childCount,
          lessThanOrEqualTo(mountedCardCount + 1),
          reason:
              'Only mounted cards and the new work stay in the list '
              'while removed cards collapse.',
        );
        await tester.pumpAndSettle();
        expect(find.text('New work'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets('detail download button opens the work download page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    await fixture.languageProvider.setLanguage(AppLanguage.en);
    final work = _work();

    await tester.pumpWidget(
      fixture.build(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAsmrWorkDetailSheet(context, work),
            child: const Text('Open detail'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open detail'));
    await pumpUntilFound(tester, find.byType(WorkDetailPage));
    await pumpUntilNotFound(
      tester,
      find.byKey(const ValueKey('work_detail_entries_skeleton')),
    );
    await pumpAndSettleWithAsync(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('asmr_work_detail_download')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AsmrDownloadPage), findsOneWidget);
    expect(find.byType(TopPageHeader), findsOneWidget);
    expect(find.byType(HeaderFloatingSurface), findsWidgets);
    expect(
      tester.widget<AsmrDownloadPage>(find.byType(AsmrDownloadPage)).work!.id,
      work.id,
    );
    expect(find.text('Work details'), findsNothing);
    expect(find.textContaining('/'), findsNothing);
  });

  testWidgets(
    'download page shows batch progress when multiple works are being downloaded',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final work = _work();

      await tester.pumpWidget(
        fixture.build(
          AsmrDownloadPage(work: work, batchIndex: 2, batchTotal: 5),
        ),
      );
      await tester.pump();

      expect(find.byType(AsmrDownloadPage), findsOneWidget);
      expect(find.text('2/5'), findsOneWidget);
    },
  );

  testWidgets('download skeletons fade out for 300ms as data arrives', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final workResult = Completer<AsmrWork?>();
    final trackTree = Completer<List<AsmrTrackFile>>();
    final controller =
        _TestFavoritesAsmrLibraryController(
            createTestAsmrServices(),
            const <AsmrWork>[],
          )
          ..pendingWork = workResult.future
          ..pendingTrackTree = trackTree.future;
    final downloads = AsmrDownloadManager(persistTasks: false);
    addTearDown(controller.dispose);
    addTearDown(downloads.dispose);

    await tester.pumpWidget(
      fixture.build(
        const AsmrDownloadPage(initialRjCode: 'RJ000123'),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
          asmrDownloadManagerProvider.overrideWithValue(downloads),
        ],
      ),
    );
    await tester.pump();
    final summarySkeleton = find.byKey(
      const ValueKey<String>('asmr_download_summary_skeleton'),
    );
    expect(summarySkeleton, findsOneWidget);
    expect(find.byType(FileTreeSkeleton), findsOneWidget);

    workResult.complete(_work());
    await tester.pump();
    await tester.pump();
    expect(summarySkeleton, findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('asmr_download_summary')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 1));
    const halfFade = Duration(milliseconds: 180);
    await tester.pump(halfFade);
    expect(summarySkeleton, findsOneWidget);
    await tester.pump(
      kAppFadeDuration - halfFade - const Duration(milliseconds: 2),
    );
    expect(summarySkeleton, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2));
    expect(summarySkeleton, findsNothing);

    trackTree.complete(const <AsmrTrackFile>[]);
    await tester.pump();
    await tester.pump();
    expect(
      tester
          .widget<PlaceholderContentTransition>(
            find.byType(PlaceholderContentTransition),
          )
          .duration,
      kPlaceholderContentTransitionDuration,
    );
    expect(find.byType(FileTreeSkeleton), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(FileTreeSkeleton), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(FileTreeSkeleton), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('asmr_download_file_list')),
      findsOneWidget,
    );
  });

  testWidgets(
    'collection selection and undoing Want to listen are independent',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final collections = TestCollectionStore();
      addTearDown(collections.dispose);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);

      final work = _work();
      final controller = _TestFavoritesAsmrLibraryController(
        createTestAsmrServices(),
        <AsmrWork>[work],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        fixture.build(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAsmrWorkDetailSheet(context, work),
              child: const Text('Open detail'),
            ),
          ),
          overrides: [
            collectionStoreProvider.overrideWithValue(collections),
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.tap(find.text('Open detail'));
      await pumpUntilFound(tester, find.byType(WorkDetailPage));
      await pumpUntilNotFound(
        tester,
        find.byKey(const ValueKey('work_detail_entries_skeleton')),
      );
      await pumpAndSettleWithAsync(tester);

      final favoriteButtonFinder = find.byKey(
        const ValueKey<String>('work_review_status_marked'),
      );
      final downloadButtonFinder = find.byKey(
        const ValueKey<String>('asmr_work_detail_download'),
      );

      expect(favoriteButtonFinder, findsOneWidget);
      expect(downloadButtonFinder, findsOneWidget);

      final collect = find.byKey(const ValueKey('work_detail_collect'));
      expect(tester.getRect(collect).left, tester.getRect(downloadButtonFinder).right);
      await tester.tap(collect);
      await tester.pumpAndSettle();
      expect(find.text(fixture.languageProvider.tr('collection_choose')), findsOneWidget);
      await tester.tap(find.text(fixture.languageProvider.tr('cancel')));
      await tester.pumpAndSettle();
      expect(collections.rows, isEmpty);

      final downloadBottom = tester.getBottomLeft(downloadButtonFinder).dy;
      final favoriteTop = tester.getTopLeft(favoriteButtonFinder).dy;
      expect(downloadBottom, lessThanOrEqualTo(favoriteTop));

      expect(controller.isFavorite(work.workKey), isTrue);

      await tester.tap(favoriteButtonFinder);
      await tester.pump();

      expect(controller.isFavorite(work.workKey), isFalse);

      expect(find.text('已取消想听。'), findsOneWidget);
      final undoButtonFinder = find.text('撤销 (5s)');
      expect(undoButtonFinder, findsOneWidget);

      await tester.tap(undoButtonFinder);
      await tester.pump();

      expect(controller.isFavorite(work.workKey), isTrue);
      final selectedIcon = find.descendant(
        of: favoriteButtonFinder,
        matching: find.byIcon(Icons.bookmark_rounded),
      );
      await pumpUntilFound(tester, selectedIcon);
      expect(selectedIcon, findsOneWidget);
    },
  );

  testWidgets('wide ASMR category lays cards out from left to right', (
    WidgetTester tester,
  ) async {
    setTestViewport(tester, const Size(1200, 800));
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    await fixture.languageProvider.setLanguage(AppLanguage.zh);
    final controller = _TestFavoritesAsmrLibraryController(
      createTestAsmrServices(),
      <AsmrWork>[
        _work(id: 91, title: 'First wide ASMR work'),
        _work(id: 92, title: 'Second wide ASMR work'),
      ],
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      fixture.build(
        const AsmrTab(),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('收听状态'));
    await tester.pumpAndSettle();

    final first = find.byKey(
      ValueKey<String>('asmr-work-${_work(id: 91).workKey}'),
    );
    final second = find.byKey(
      ValueKey<String>('asmr-work-${_work(id: 92).workKey}'),
    );
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(
      tester.getTopLeft(first).dy,
      closeTo(tester.getTopLeft(second).dy, 1),
    );
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
  });

  testWidgets(
    'unfavoriting a work in favorites category animates card collapse and shifts items below upward',
    (WidgetTester tester) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);

      final work1 = _work(id: 101, title: 'First Favorite Work');
      final work2 = _work(id: 102, title: 'Second Favorite Work');
      final controller = _TestFavoritesAsmrLibraryController(
        createTestAsmrServices(),
        <AsmrWork>[work1, work2],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      await tester.pump(coordinator.idleDelay);
      await tester.pumpAndSettle();

      expect(find.text('First Favorite Work'), findsOneWidget);
      expect(find.text('Second Favorite Work'), findsOneWidget);

      final work2InitialTop = tester
          .getTopLeft(find.text('Second Favorite Work'))
          .dy;

      controller.updateFavorites(<AsmrWork>[work2]);
      await tester.pump();

      expect(find.text('First Favorite Work'), findsOneWidget);
      expect(find.text('Second Favorite Work'), findsOneWidget);

      final sizeTransitionFinder = find.ancestor(
        of: find.byKey(ValueKey<String>('asmr-work-${_work(id: 101).workKey}')),
        matching: find.byType(SizeTransition),
      );
      expect(sizeTransitionFinder, findsOneWidget);
      final sizeTransition = tester.widget<SizeTransition>(
        sizeTransitionFinder,
      );
      expect(sizeTransition.sizeFactor.value, 1.0);

      await tester.pump(const Duration(milliseconds: 130));
      expect(sizeTransition.sizeFactor.value, lessThan(1.0));
      expect(sizeTransition.sizeFactor.value, greaterThan(0.0));

      final work2MidTop = tester
          .getTopLeft(find.text('Second Favorite Work'))
          .dy;
      expect(work2MidTop, lessThan(work2InitialTop));

      await tester.pumpAndSettle();

      expect(find.text('First Favorite Work'), findsNothing);
      expect(find.text('Second Favorite Work'), findsOneWidget);

      final work2FinalTop = tester
          .getTopLeft(find.text('Second Favorite Work'))
          .dy;
      expect(work2FinalTop, lessThan(work2MidTop));
    },
  );

  testWidgets(
    'ASMR work card stays in place on left swipe and tap opens WorkDetailPage',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);

      final work = _work(id: 201, title: 'Swipe Test Work');
      final controller = _TestFavoritesAsmrLibraryController(
        createTestAsmrServices(),
        <AsmrWork>[work],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();

      final card = find.byKey(
        ValueKey<String>('asmr-work-${_work(id: 201).workKey}'),
      );
      expect(card, findsOneWidget);
      final swipeCard = find.descendant(
        of: card,
        matching: find.byType(SwipeRevealCard),
      );
      expect(swipeCard, findsOneWidget);
      // The card tap surface must live inside the swipe card surface. An
      // InkWell outside of it paints its highlight and ripple below the opaque
      // closed background, so presses looked different from playlist rows.
      expect(
        find.ancestor(of: swipeCard, matching: find.bySubtype<InkWell>()),
        findsNothing,
      );
      expect(
        find.descendant(of: swipeCard, matching: find.bySubtype<InkWell>()),
        findsWidgets,
      );

      final content = find.descendant(
        of: card,
        matching: find.byType(LibraryLikeMetadataWorkCardContent),
      );
      final before = tester.getRect(content);
      await tester.drag(card, const Offset(-180, 0));
      await tester.pumpAndSettle();

      expect(tester.getRect(content), before);
      expect(find.byTooltip('收藏'), findsNothing);
      expect(find.byTooltip('下载'), findsNothing);
      expect(find.byTooltip('查看作品详细信息'), findsNothing);
      expect(find.text('查看文档/文本'), findsNothing);
      expect(find.byIcon(Icons.description_outlined), findsNothing);

      // Tapping card opens WorkDetailPage
      await tester.tap(card);
      await pumpUntilFound(tester, find.byType(WorkDetailPage));
      await pumpUntilNotFound(
        tester,
        find.byKey(const ValueKey('work_detail_entries_skeleton')),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(WorkDetailPage), findsOneWidget);
      expect(find.text('Swipe Test Work'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final inSearch in <bool>[false, true]) {
    final page = inSearch ? 'search' : 'main';
    final keyPrefix = inSearch ? 'asmr_search' : 'asmr';

    testWidgets('$page batch play uses one ordered temporary session', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        nativePlaybackChannel,
        (_) async => <String, Object?>{'ok': true, 'value': null},
      );
      addTearDown(() => messenger.setMockMethodCallHandler(nativePlaybackChannel, null));
      final works = [
        _work(id: 321, title: 'Batch one'),
        _work(id: 322, title: 'Batch two'),
      ];
      final controller = _BatchAsmrLibraryController(
        createTestAsmrServices(),
        works,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
            asmrPlaybackCoordinatorProvider.overrideWithValue(
              AsmrPlaybackCoordinator(source: controller, launcher: fixture.playback),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.enterText(find.byType(TextField), 'Batch');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
      }
      await tester.longPress(find.byKey(ValueKey('asmr-work-${works.last.workKey}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('asmr-work-${works.first.workKey}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('${keyPrefix}_batch_play_button')));
      await pumpAndSettleWithAsync(tester);
      final session = fixture.playback.sessions.values.single;
      expect(session.isTemporary, isTrue);
      expect(session.playbackError, isNull);
      expect(session.playbackRequested, isTrue);
      expect(session.customQueueTracks?.map((track) => track.path), [
        '/asmr/321.mp3',
        '/asmr/322.mp3',
      ]);
      await tester.pump(PlaybackSession.loadingIndicatorThreshold);
    });

    testWidgets('$page batch add shows feedback and exits selection', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final work = _work(id: 301, title: 'Batch work');
      final controller = _BatchAsmrLibraryController(createTestAsmrServices(), [
        work,
      ]);
      addTearDown(controller.dispose);
      final coordinator = AsmrPlaybackCoordinator(
        source: controller,
        launcher: fixture.playback,
      );
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
            asmrPlaybackCoordinatorProvider.overrideWithValue(coordinator),
          ],
        ),
      );
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.tap(
          find.byKey(const ValueKey<String>('asmr_search_button')),
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.enterText(find.byType(TextField), 'Batch');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
      }
      await pumpUntilFound(
        tester,
        find.byKey(ValueKey('asmr-work-${work.workKey}')),
      );
      await tester.longPress(find.byKey(ValueKey('asmr-work-${work.workKey}')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey<String>('${keyPrefix}_batch_selection_header')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(ValueKey<String>('${keyPrefix}_batch_add_button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('已添加 1 个作品至播放列表'), findsOneWidget);
      expect(
        find.byKey(ValueKey<String>('${keyPrefix}_batch_selection_header')),
        findsNothing,
      );
      expect(fixture.playback.sessions, hasLength(1));
    });

    testWidgets(
      '$page batch add retains empty and failed works and retries only failures',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        final first = _work(id: 401, title: 'Batch first');
        final failed = _work(id: 402, title: 'Batch failed');
        final empty = _work(id: 403, title: 'Batch empty');
        final controller = _BatchAsmrLibraryController(
          createTestAsmrServices(),
          [first, failed, empty],
        );
        controller.failedWorkIds.add(failed.id);
        controller.emptyWorkIds.add(empty.id);
        addTearDown(controller.dispose);
        final coordinator = AsmrPlaybackCoordinator(
          source: controller,
          launcher: fixture.playback,
        );
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              asmrPlaybackCoordinatorProvider.overrideWithValue(coordinator),
            ],
          ),
        );
        await tester.pumpAndSettle();
        if (inSearch) {
          await tester.tap(
            find.byKey(const ValueKey<String>('asmr_search_button')),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();
        if (inSearch) {
          await tester.enterText(find.byType(TextField), 'Batch');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
        }
        await tester.longPress(
          find.byKey(ValueKey('asmr-work-${first.workKey}')),
        );
        await tester.pumpAndSettle();
        await tester.longPress(
          find.byKey(ValueKey('asmr-work-${failed.workKey}')),
        );
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '2'}),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(ValueKey('${keyPrefix}_batch_select_all_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('${keyPrefix}_batch_add_button')));
        await tester.pumpAndSettle();
        expect(controller.loadedWorkIds, [first.id, failed.id, empty.id]);
        expect(
          find.text(
            fixture.languageProvider.tr('batch_added_to_playlist_result', {
              'success': 1,
              'failed': 2,
            }),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('${keyPrefix}_batch_selection_header')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(
            fixture.languageProvider.tr('selected_count', {'count': '2'}),
          ),
          findsOneWidget,
        );
        controller.failedWorkIds.clear();
        controller.emptyWorkIds.clear();
        expect(
          fixture.uiOperationService.isBusy(
            const UiOperationScope('asmr:batch-add'),
          ),
          isFalse,
        );
        final feedback = find.text(
          fixture.languageProvider.tr('batch_added_to_playlist_result', {
            'success': 1,
            'failed': 2,
          }),
        );
        await tester.drag(
          find.ancestor(of: feedback, matching: find.byType(Dismissible)),
          const Offset(900, 0),
        );
        await tester.pumpAndSettle();
        expect(feedback, findsNothing);
        final retryButton = find.byKey(
          ValueKey('${keyPrefix}_batch_add_button'),
        );
        expect(tester.widget<IconButton>(retryButton).onPressed, isNotNull);
        await tester.tap(retryButton);
        await tester.pumpAndSettle();
        expect(controller.loadedWorkIds, [
          first.id,
          failed.id,
          empty.id,
          failed.id,
          empty.id,
        ]);
        expect(
          find.byKey(ValueKey('${keyPrefix}_batch_selection_header')),
          findsNothing,
        );
        expect(fixture.playback.sessions, hasLength(3));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '$page batch download skips explicitly and Back cancels remaining works',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        await fixture.languageProvider.setLanguage(AppLanguage.zh);
        final works = [
          for (var id = 501; id <= 503; id++) _work(id: id, title: 'Batch $id'),
        ];
        final controller = _BatchAsmrLibraryController(
          createTestAsmrServices(),
          works,
        );
        final downloads = AsmrDownloadManager(persistTasks: false);
        addTearDown(controller.dispose);
        addTearDown(downloads.dispose);
        await tester.pumpWidget(
          fixture.build(
            const AsmrTab(),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              asmrDownloadManagerProvider.overrideWithValue(downloads),
            ],
          ),
        );
        await tester.pumpAndSettle();
        if (inSearch) {
          await tester.tap(
            find.byKey(const ValueKey<String>('asmr_search_button')),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('收听状态'));
        await tester.pumpAndSettle();
        if (inSearch) {
          await tester.enterText(find.byType(TextField), 'Batch');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
        }
        await tester.longPress(
          find.byKey(ValueKey('asmr-work-${works.first.workKey}')),
        );
        await tester.pumpAndSettle();
        for (final work in works.skip(1)) {
          await tester.tap(find.byKey(ValueKey('asmr-work-${work.workKey}')));
          await tester.pumpAndSettle();
        }
        await tester.tap(
          find.byKey(ValueKey('${keyPrefix}_batch_download_button')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AsmrDownloadPage>(find.byType(AsmrDownloadPage))
              .work!
              .id,
          501,
        );
        await tester.tap(find.byKey(const ValueKey('asmr_download_skip_work')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AsmrDownloadPage>(find.byType(AsmrDownloadPage))
              .work!
              .id,
          502,
        );
        await tester.tap(find.bySubtype<BackButton>().last);
        await tester.pumpAndSettle();
        expect(find.byType(AsmrDownloadPage), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('$page batch collection keeps listening status', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final collections = TestCollectionStore();
      addTearDown(collections.dispose);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await fixture.languageProvider.setLanguage(AppLanguage.zh);
      final work = _work(id: 302, title: 'Favorite batch work');
      final controller = _BatchAsmrLibraryController(createTestAsmrServices(), [
        work,
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        fixture.build(
          const AsmrTab(),
          overrides: [
            collectionStoreProvider.overrideWithValue(collections),
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.tap(
          find.byKey(const ValueKey<String>('asmr_search_button')),
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('收听状态'));
      await tester.pumpAndSettle();
      if (inSearch) {
        await tester.enterText(find.byType(TextField), 'Batch');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
      }
      await pumpUntilFound(
        tester,
        find.byKey(ValueKey('asmr-work-${work.workKey}')),
      );
      await tester.longPress(find.byKey(ValueKey('asmr-work-${work.workKey}')));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(ValueKey<String>('${keyPrefix}_batch_favorite_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(fixture.languageProvider.tr('collection_choose')),
        findsOneWidget,
      );
      expect(
        find.text(fixture.languageProvider.tr('collection_new')),
        findsOneWidget,
      );
      expect(find.text('已取消想听。'), findsNothing);
      expect(controller.favoriteWorks.map((work) => work.id), contains(302));
    });
  }
}

class _TestFavoritesAsmrLibraryController extends AsmrLibraryController
    with TestAsmrCategoryViewOverrides {
  _TestFavoritesAsmrLibraryController(
    TestAsmrServices services,
    List<AsmrWork> initialWorks,
  ) : favoriteWorks = List.of(initialWorks),
      super(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );

  @override
  Future<void> ensureSearchSuggestions({bool force = false}) async {}

  List<AsmrWork> favoriteWorks;
  Future<AsmrWork?>? pendingWork;
  Future<List<AsmrTrackFile>>? pendingTrackTree;
  int _revision = 0;
  bool hasMore = false;

  @override
  Future<AsmrWork?> findWorkByRjCode(String rjCode) => pendingWork!;

  @override
  Future<List<AsmrTrackFile>> ensureTrackTree(
    AsmrWork work, {
    bool forceRefresh = false,
  }) => pendingTrackTree ?? Future.value(const <AsmrTrackFile>[]);

  void updateFavorites(List<AsmrWork> next) {
    favoriteWorks = List.of(next);
    _revision++;
    notifyListeners();
  }

  @override
  bool isFavorite(String workId) =>
      favoriteWorks.any((w) => w.workKey == workId);

  @override
  Future<void> toggleFavorite(AsmrWork work) async {
    final contains = favoriteWorks.any((w) => w.workKey == work.workKey);
    if (contains) {
      favoriteWorks.removeWhere((w) => w.workKey == work.workKey);
    } else {
      favoriteWorks.add(work.copyWith(isFavorite: true));
    }
    _revision++;
    notifyListeners();
  }

  @override
  Future<void> setFavorites(
    List<AsmrWork> works, {
    required bool favorite,
  }) async {
    final ids = works.map((w) => w.workKey).toSet();
    if (favorite) {
      for (final work in works) {
        if (!favoriteWorks.any((w) => w.workKey == work.workKey)) {
          favoriteWorks.add(work.copyWith(isFavorite: true));
        }
      }
    } else {
      favoriteWorks.removeWhere((w) => ids.contains(w.workKey));
    }
    _revision++;
    notifyListeners();
  }

  @override
  Future<void> ensureCategoryLoaded(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {}
  @override
  Future<void> initialize({AsmrContentLanguage? defaultLanguage}) async {}

  @override
  Future<void> refreshCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {}

  @override
  Future<void> loadMoreCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
    Object? expectedPaginationToken,
  }) async {}

  @override
  Future<void> restoreAsmrAccountSession({bool force = false}) async {}

  @override
  AsmrLibraryGlobalViewState get globalViewState => AsmrLibraryGlobalViewState(
    initialized: true,
    visibleCategories: kDefaultVisibleAsmrCategories,
    contentLanguage: AsmrContentLanguage.zh,
    contentLanguagePreference: ContentLanguagePreference.followPage,
    revision: _revision,
  );

  @override
  List<AsmrWork> worksFor(AsmrCategoryType category) =>
      category == AsmrCategoryType.favorites
      ? favoriteWorks
      : const <AsmrWork>[];

  @override
  AsmrCategoryViewState categoryViewState(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    final works = worksFor(category);
    return AsmrCategoryViewState(
      category: category,
      works: works,
      isLoading: false,
      isLoadingMore: false,
      isRefreshing: false,
      isStale: false,
      hasAttemptedLoad: true,
      hasMore: hasMore,
      needsLoadMoreRetry: false,
      totalCount: works.length,
      activeQuery: searchQuery,
      lastError: null,
      operationError: null,
      revision: _revision,
    );
  }
}

class _RecordingTabCoverCache extends CoverArtworkCacheService {
  _RecordingTabCoverCache() : super(libraryService: LibraryService());

  final started = <String>[];
  final pending = <String, Completer<String?>>{};
  bool _released = false;

  @override
  Future<String?> futureForRemoteCover(String url) {
    if (_released) return Future<String?>.value();
    started.add(url);
    return (pending[url] = Completer<String?>()).future;
  }

  void releaseAll() {
    _released = true;
    for (final completer in pending.values) {
      if (!completer.isCompleted) completer.complete(null);
    }
  }
}

class _LoadedTabAsmrController extends _TestFavoritesAsmrLibraryController {
  _LoadedTabAsmrController(super.services, super.initialWorks);

  final refreshRequests = <AsmrCategoryType>[];
  final ensureLanguages = <AppLanguage>[];

  @override
  Future<void> ensureCategoryLoaded(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {
    ensureLanguages.add(pageLanguage);
  }

  @override
  bool get initialized => true;

  @override
  bool hasLoadedCategory(AsmrCategoryType category) => true;

  @override
  bool setPageLanguage(AppLanguage language) {
    final changed = pageLanguage != language;
    super.setPageLanguage(language);
    return changed;
  }

  @override
  Future<void> refreshCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {
    refreshRequests.add(category);
  }
}

class _BatchAsmrLibraryController extends _TestFavoritesAsmrLibraryController {
  _BatchAsmrLibraryController(super.services, super.initialWorks);

  final failedWorkIds = <int>{};
  final emptyWorkIds = <int>{};
  final loadedWorkIds = <int>[];

  @override
  Future<List<MusicTrack>> loadPlayableTracks(AsmrWork work) async {
    loadedWorkIds.add(work.id);
    if (failedWorkIds.contains(work.id)) throw StateError('unavailable work');
    if (emptyWorkIds.contains(work.id)) return [];
    return [
      testMusicTrack(
        name: work.title,
        path: '/asmr/${work.id}.mp3',
        groupKey: '/asmr/${work.id}',
        groupTitle: work.title,
      ),
    ];
  }

  @override
  Future<void> recordHistory(AsmrWork work) async {}
}

AsmrWork _work({
  int id = 123,
  String title = 'Test work',
  List<String> voiceActors = const <String>[],
  List<String> tags = const <String>[],
  String coverUrl = '',
  String thumbnailUrl = '',
  String mainCoverUrl = '',
  Duration duration = Duration.zero,
}) => AsmrWork(
  id: id,
  title: title,
  circleName: 'Test circle',
  sourceId: 'RJ000$id',
  sourceType: 'asmr',
  sourceUrl: '',
  coverUrl: coverUrl,
  thumbnailUrl: thumbnailUrl,
  mainCoverUrl: mainCoverUrl,
  releaseDate: null,
  createDate: null,
  duration: duration,
  dlCount: 0,
  reviewCount: 0,
  rating: 0,
  voiceActors: voiceActors,
  tags: tags,
  isFavorite: true,
);
