import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/drag_only_scrollbar.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _SlowImage extends ImageProvider<_SlowImage> {
  final ready = Completer<ImageInfo>();
  int loads = 0;

  @override
  Future<_SlowImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_SlowImage key, ImageDecoderCallback decode) {
    loads++;
    return OneFrameImageStreamCompleter(ready.future);
  }

  Future<void> complete(WidgetTester tester) async {
    final image = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xFF336699), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(4, 4);
      picture.dispose();
      return image;
    });
    ready.complete(ImageInfo(image: image!));
  }
}

void main() {
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(() {
    releaseRetainedCoverImages();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    interaction.resetForTest();
  });

  testWidgets(
    'visible cold browse decode uses its layout frame before the 300ms fade',
    (tester) async {
      final first = _SlowImage();
      final second = _SlowImage();
      final third = _SlowImage();
      await tester.pumpWidget(
        MaterialApp(
          home: ListView(
            children: [
              for (final provider in [first, second, third])
                SizedBox(
                  height: 50,
                  child: RetryingImage(
                    retryKey: provider,
                    browseThumbnail: true,
                    imageProviderBuilder: () => provider,
                    fallbackBuilder: (_) => SizedBox(key: ValueKey(provider)),
                  ),
                ),
            ],
          ),
        ),
      );
      // Up to 2 visible decodes start concurrently on mobile.
      expect(first.loads + second.loads + third.loads, 2);
      final started = [
        for (final provider in [first, second, third])
          if (provider.loads == 1) provider,
      ];
      final queued = [
        for (final provider in [first, second, third])
          if (provider.loads == 0) provider,
      ].single;
      await started.first.complete(tester);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(queued.loads, 1);
      final placeholder = find.byKey(ValueKey(started.first));
      expect(placeholder, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(placeholder, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 180));
      expect(placeholder, findsNothing);
      await started.last.complete(tester);
      await queued.complete(tester);
      await tester.pumpAndSettle();
    },
  );

  for (final browse in [false, true]) {
    testWidgets(
      'cover fade leaves idle work and metadata unblocked (browse=$browse)',
      (tester) async {
        final provider = _SlowImage();
        const placeholderKey = ValueKey('cold-cover-placeholder');
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox.square(
                dimension: 40,
                child: RetryingImage(
                  retryKey: provider,
                  browseThumbnail: browse,
                  imageProviderBuilder: () => provider,
                  fallbackBuilder: (_) =>
                      const ColoredBox(key: placeholderKey, color: Colors.pink),
                ),
              ),
            ),
          ),
        );
        for (var frame = 0; frame < 5 && provider.loads == 0; frame++) {
          await tester.pump();
        }
        expect(provider.loads, 1);
        await provider.complete(tester);
        await tester.pump();
        await tester.pump();
        await tester.pump();
        expect(interaction.isInteracting, isFalse);
        var metadataCommitted = false;
        var prefetchStarted = false;
        interaction.scheduleCommit(
          key: 'metadata-during-cover-fade',
          structural: true,
          commit: () => metadataCommitted = true,
        );
        interaction.scheduleAfterIdle(
          key: 'prefetch-during-cover-fade',
          generation: interaction.generation,
          priority: 0,
          task: () async => prefetchStarted = true,
        );
        final halfTransition = kPlaceholderContentTransitionDuration ~/ 2;
        await tester.pump(halfTransition);
        expect(metadataCommitted, isTrue);
        expect(prefetchStarted, isTrue);
        final fade = find
            .ancestor(
              of: find.byKey(placeholderKey),
              matching: find.bySubtype<FadeTransition>(),
            )
            .first;
        expect(
          tester.widget<FadeTransition>(fade).opacity.value,
          closeTo(1 - kAppSpringCurve.transform(0.5), 0.001),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(placeholderKey), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'browse cover retains its 300ms fade while scrolling without blocking the next decode',
    (tester) async {
      final maxVisible =
          defaultTargetPlatform == TargetPlatform.windows ? 4 : 2;
      final first = _SlowImage();
      final fillers = List.generate(maxVisible - 1, (_) => _SlowImage());
      final second = _SlowImage();
      late BuildContext scope;
      Widget cover(_SlowImage provider) => SizedBox.square(
        dimension: 40,
        child: RetryingImage(
          retryKey: provider,
          browseThumbnail: true,
          retainInImageCache: true,
          imageProviderBuilder: () => provider,
          fallbackBuilder: (_) =>
              ColoredBox(key: ValueKey(provider), color: Colors.pink),
        ),
      );
      Widget page({bool both = true}) => MaterialApp(
        home: ScrollActivityGate(
          child: Builder(
            builder: (context) {
              scope = context;
              return Column(
                children: [
                  cover(first),
                  if (both) ...[for (final filler in fillers) cover(filler), cover(second)],
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpWidget(page());
      for (var frame = 0; frame < 5 && first.loads == 0; frame++) {
        await tester.pump();
      }
      expect(first.loads, 1);
      for (final filler in fillers) {
        expect(filler.loads, 1);
      }
      expect(second.loads, 0);
      FixedScrollMetrics metrics(double pixels) => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 10000,
        pixels: pixels,
        viewportDimension: 100,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(
        metrics: metrics(0),
        context: scope,
      ).dispatch(scope);
      await first.complete(tester);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final placeholder = find.byKey(ValueKey(first));
      final fade = find
          .ancestor(of: placeholder, matching: find.bySubtype<FadeTransition>())
          .first;
      expect(fade, findsOneWidget);
      expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
      expect(interaction.isVisualUpdateDeferred, isFalse);
      final imageElement = tester.element(find.byType(Image).first);
      final halfTransition = kPlaceholderContentTransitionDuration ~/ 2;
      await tester.pump(halfTransition);
      expect(
        second.loads,
        1,
        reason: 'A fading cover must not hold the decode budget',
      );
      expect(
        tester.widget<FadeTransition>(fade).opacity.value,
        closeTo(1 - kAppSpringCurve.transform(0.5), 0.001),
      );
      ScrollUpdateNotification(
        metrics: metrics(100),
        context: scope,
        scrollDelta: 100,
      ).dispatch(scope);
      await tester.pump(
        kPlaceholderContentTransitionDuration -
            halfTransition -
            const Duration(milliseconds: 1),
      );
      expect(placeholder, findsOneWidget);
      expect(tester.element(find.byType(Image).first), same(imageElement));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(
        tester.widget<FadeTransition>(fade).opacity.value,
        closeTo(0, 0.001),
      );
      await tester.pumpAndSettle();
      expect(placeholder, findsNothing);
      for (final filler in fillers) {
        await filler.complete(tester);
      }
      await second.complete(tester);
      ScrollEndNotification(
        metrics: metrics(100),
        context: scope,
      ).dispatch(scope);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page(both: false));
      expect(
        find.byKey(ValueKey(first)),
        findsNothing,
        reason: 'Cached covers must not replay the transition',
      );
      expect(first.loads, 1);
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    '1000 full cards bound cold decodes during fast reverse scrolling',
    (tester) async {
      setTestViewport(tester, const Size(450, 650));
      final reports = <Map<String, Object>>[];
      for (final budgeted in [false, true]) {
        final providers = List.generate(1000, (_) => _SlowImage());
        var mounts = 0;
        var layouts = 0;
        var maxMounted = 0;
        final stopwatch = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            home: ScrollActivityGate(
              child: ListView.builder(
                itemCount: providers.length,
                itemExtent: LibraryLikeCardMetrics.rootTileHeight,
                cacheExtent: 320,
                itemBuilder: (context, index) {
                  mounts++;
                  return _LayoutCounter(
                    onLayout: () => layouts++,
                    child: SwipeRevealCard(
                      shape: LibraryLikeCardMetrics.cardShape,
                      onRemove: () {},
                      actionLabel: 'Remove',
                      removeTooltip: 'Remove',
                      child: LibraryLikeWorkCardContent(
                        title: 'Work $index with a descriptive title',
                        lines: const [
                          LibraryLikeInfoLineData(
                            'Tags',
                            'ASMR',
                            icon: Icons.label,
                          ),
                          LibraryLikeInfoLineData(
                            'Circle',
                            'Studio',
                            icon: Icons.storefront,
                          ),
                        ],
                        coverBuilder: (width) => SizedBox(
                          width: width,
                          height: 90,
                          child: RetryingImage(
                            retryKey: providers[index],
                            browseThumbnail: budgeted,
                            loadDuringFastScroll: budgeted,
                            deferLoadDuringInteraction: !budgeted,
                            imageProviderBuilder: () => providers[index],
                            fallbackBuilder: (_) => const SizedBox(),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(ListView)),
        );
        for (final direction in [-1, 1]) {
          for (var frame = 0; frame < 30; frame++) {
            await gesture.moveBy(Offset(0, direction * 45));
            await tester.pump(const Duration(milliseconds: 16));
            final mounted = find.byType(SwipeRevealCard).evaluate().length;
            if (mounted > maxMounted) maxMounted = mounted;
            expect(mounted, lessThan(30));
          }
        }
        stopwatch.stop();
        final started = providers
            .where((provider) => provider.loads > 0)
            .toList();
        reports.add({
          'policy': budgeted ? 'prepared browse' : 'previous',
          'mounts': mounts,
          'layouts': layouts,
          'peakMounted': maxMounted,
          'coldDecodesInFlight': started.length,
          'testElapsedUs': stopwatch.elapsedMicroseconds,
        });
        final maxBudgeted =
            defaultTargetPlatform == TargetPlatform.windows ? 4 : 2;
        if (budgeted) {
          expect(started.length, lessThanOrEqualTo(maxBudgeted));
        } else {
          expect(started.length, greaterThan(maxBudgeted));
        }
        await gesture.cancel();
        await tester.pumpWidget(const SizedBox());
        for (final provider in started) {
          await provider.complete(tester);
        }
        await tester.pumpAndSettle();
        interaction.resetForTest();
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        await tester.pump();
      }
      debugPrint('BROWSE_SCROLL_BUDGET $reports');
      expect(reports.last['mounts'], reports.first['mounts']);
      expect(
        reports.last['layouts'] as int,
        lessThanOrEqualTo(reports.first['layouts'] as int),
      );
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'browse decodes wait for the first frame, skip retired requests and deduplicate',
    (tester) async {
      final first = _SlowImage();
      final second = _SlowImage();
      final retired = _SlowImage();
      final visible = _SlowImage();
      var retiredActive = true;
      final firstLoad = warmBrowseThumbnail(
        first,
        ImageConfiguration.empty,
        isActive: () => true,
      );
      final secondLoad = warmBrowseThumbnail(
        second,
        ImageConfiguration.empty,
        isActive: () => true,
      );
      final obsolete = warmBrowseThumbnail(
        retired,
        ImageConfiguration.empty,
        isActive: () => retiredActive,
      );
      final visibleLoad = warmBrowseThumbnail(
        visible,
        ImageConfiguration.empty,
        isActive: () => true,
        priority: 0,
      );
      final duplicate = warmBrowseThumbnail(
        visible,
        ImageConfiguration.empty,
        isActive: () => true,
        priority: 0,
      );
      expect(identical(visibleLoad, duplicate), isTrue);
      await tester.pump();
      expect(first.loads, 1);
      expect(second.loads, 1);
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(visible.loads, 0);
      }
      retiredActive = false;
      await first.complete(tester);
      await tester.pump();
      await firstLoad;
      await tester.pump();
      expect(visible.loads, 1);
      expect(retired.loads, 0);
      await second.complete(tester);
      await visible.complete(tester);
      await tester.pump();
      await secondLoad;
      await visibleLoad;
      await obsolete;
      expect(visible.loads, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('visible cover takes a slot while an idle prefetch is decoding', (
    tester,
  ) async {
    final runningPrefetch = _SlowImage();
    final promoted = _SlowImage();
    final secondVisible = _SlowImage();
    final thirdVisible = _SlowImage();
    final oldViewport = warmBrowseThumbnail(
      runningPrefetch,
      ImageConfiguration.empty,
      isActive: () => true,
      prefetch: true,
    );
    final queuedPrefetch = warmBrowseThumbnail(
      promoted,
      ImageConfiguration.empty,
      isActive: () => true,
      prefetch: true,
    );
    await tester.pump();
    expect(runningPrefetch.loads, 1);
    expect(promoted.loads, 0);

    final currentViewport = warmBrowseThumbnail(
      promoted,
      ImageConfiguration.empty,
      isActive: () => true,
    );
    final following = warmBrowseThumbnail(
      secondVisible,
      ImageConfiguration.empty,
      isActive: () => true,
    );
    final queued = warmBrowseThumbnail(
      thirdVisible,
      ImageConfiguration.empty,
      isActive: () => true,
    );
    expect(identical(queuedPrefetch, currentViewport), isTrue);
    // Frame 0 had 1 prefetch start, leaving 1 visible start slot on mobile;
    // the second visible cover starts on the next frame while the third queues.
    expect(promoted.loads, 1);
    expect(secondVisible.loads, 0);
    await tester.pump(const Duration(milliseconds: 16));
    expect(secondVisible.loads, 1);
    expect(thirdVisible.loads, 0);
    expect(runningPrefetch.ready.isCompleted, isFalse);

    await promoted.complete(tester);
    await tester.pump(const Duration(milliseconds: 16));
    expect(thirdVisible.loads, 1);
    expect(runningPrefetch.ready.isCompleted, isFalse);
    await secondVisible.complete(tester);
    await thirdVisible.complete(tester);
    await runningPrefetch.complete(tester);
    await tester.pumpAndSettle();
    await Future.wait([oldViewport, currentViewport, following, queued]);
    expect(promoted.loads, 1);
  });

  testWidgets('decode failure releases the next thumbnail slot', (
    tester,
  ) async {
    final failed = _SlowImage();
    final next = _SlowImage();
    final failure = warmBrowseThumbnail(
      failed,
      ImageConfiguration.empty,
      isActive: () => true,
    );
    final failureExpectation = expectLater(failure, throwsStateError);
    final following = warmBrowseThumbnail(
      next,
      ImageConfiguration.empty,
      isActive: () => true,
    );
    await tester.pump();
    failed.ready.completeError(StateError('broken artwork'));
    await tester.pump();
    await failureExpectation;
    await tester.pump();
    expect(next.loads, 1);
    await next.complete(tester);
    await tester.pump();
    await following;
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'retiring a request before admission cannot hold the global decode slot',
    (tester) async {
      final retired = _SlowImage();
      final next = _SlowImage();
      var active = true;
      final obsolete = warmBrowseThumbnail(
        retired,
        ImageConfiguration.empty,
        isActive: () => active,
      );
      active = false;
      interaction.resetForTest();
      final following = warmBrowseThumbnail(
        next,
        ImageConfiguration.empty,
        isActive: () => true,
      );
      await tester.pump();
      await tester.pump();
      expect(retired.loads, 0);
      expect(next.loads, 1);
      await next.complete(tester);
      await tester.pump();
      await Future.wait([obsolete, following]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'fast scrolling decodes prepared covers, retains cached pixels and defers other cold covers',
    (tester) async {
      final warm = _SlowImage();
      final cold = _SlowImage();
      final prepared = _SlowImage();
      final seed = warmBrowseThumbnail(
        warm,
        ImageConfiguration.empty,
        isActive: () => true,
      );
      await tester.pump();
      await warm.complete(tester);
      await tester.pump();
      await seed;
      late BuildContext scope;
      var contentBuilds = 0;
      var showCovers = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: ScrollActivityGate(
            child: Builder(
              builder: (context) {
                scope = context;
                return StatefulBuilder(
                  builder: (context, setState) {
                    update = setState;
                    contentBuilds++;
                    return Column(
                      children: [
                        if (showCovers)
                          for (final provider in [warm, cold, prepared])
                            SizedBox.square(
                              dimension: 40,
                              child: RetryingImage(
                                retryKey: provider,
                                browseThumbnail: true,
                                loadDuringFastScroll: provider == prepared,
                                retainInImageCache: true,
                                imageProviderBuilder: () => provider,
                                fallbackBuilder: (_) => const SizedBox(),
                              ),
                            ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
      FixedScrollMetrics metrics(double pixels) => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 10000,
        pixels: pixels,
        viewportDimension: 100,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(
        metrics: metrics(0),
        context: scope,
      ).dispatch(scope);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      ScrollUpdateNotification(
        metrics: metrics(100),
        context: scope,
        scrollDelta: 100,
      ).dispatch(scope);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      expect(
        contentBuilds,
        1,
        reason: 'Speed observers must not rebuild the list',
      );
      update(() => showCovers = true);
      await tester.pump();
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(warm.loads, 1);
      expect(cold.loads, 0);
      expect(prepared.loads, 1);
      expect(find.byType(Image), findsOneWidget);
      await prepared.complete(tester);
      await tester.pump();
      await tester.pump();
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      expect(find.byType(Image), findsNWidgets(2));
      ScrollEndNotification(
        metrics: metrics(100),
        context: scope,
      ).dispatch(scope);
      await tester.pump(const Duration(milliseconds: 160));
      for (var frame = 0; frame < 4 && cold.loads == 0; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(cold.loads, 1);
      await cold.complete(tester);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNWidgets(3));
      expect(warm.loads, 1);
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'dragging the scrollbar loads visible cold browse covers while thumb stays held',
    (tester) async {
      setTestViewport(tester, const Size(480, 600));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final providers = List.generate(120, (_) => _SlowImage());
      late BuildContext scope;
      await tester.pumpWidget(
        MaterialApp(
          scrollBehavior: const AppScrollBehavior(),
          home: Scaffold(
            body: ScrollActivityGate(
              child: Builder(
                builder: (context) {
                  scope = context;
                  return ListView.builder(
                    controller: controller,
                    itemCount: providers.length,
                    itemExtent: 80,
                    itemBuilder: (_, index) => SizedBox(
                      height: 80,
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 64,
                            child: RetryingImage(
                              retryKey: providers[index],
                              browseThumbnail: true,
                              retainInImageCache: true,
                              imageProviderBuilder: () => providers[index],
                              fallbackBuilder: (_) =>
                                  ColoredBox(color: Colors.grey.shade300),
                            ),
                          ),
                          Text('Work $index'),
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
      await tester.pump();
      // Drain initial top-of-list decodes so slots are free before scrollbar drag.
      while (providers.any((p) => p.loads > 0 && !p.ready.isCompleted)) {
        for (final provider in providers) {
          if (provider.loads > 0 && !provider.ready.isCompleted) {
            await provider.complete(tester);
          }
        }
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();

      // On Android, the scrollbar fades in once scrolling begins.
      if (defaultTargetPlatform == TargetPlatform.android) {
        await tester.drag(find.byType(ListView), const Offset(0, -40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        while (providers.any((p) => p.loads > 0 && !p.ready.isCompleted)) {
          for (final provider in providers) {
            if (provider.loads > 0 && !provider.ready.isCompleted) {
              await provider.complete(tester);
            }
          }
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      // Grab the scrollbar thumb near the top-right edge and drag rapidly down
      // without releasing.
      final scrollbarRect = tester.getRect(find.byType(DragOnlyScrollbar));
      final thumbStart = Offset(scrollbarRect.right - 4, scrollbarRect.top + 16);
      final gesture = await tester.startGesture(thumbStart);
      await tester.pump();
      // Drag across multiple frames while in-flight decodes finish (mirroring
      // real thumbnail decodes) without releasing the scrollbar thumb.
      for (var step = 0; step < 5; step++) {
        await gesture.moveBy(const Offset(0, 60));
        await tester.pump(const Duration(milliseconds: 16));
        for (final provider in providers) {
          if (provider.loads > 0 && !provider.ready.isCompleted) {
            await provider.complete(tester);
          }
        }
      }
      // Large thumb drag jumped far down the list without triggering fast-scroll
      // cover deferral.
      expect(controller.offset, greaterThan(2000));
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isFalse,
      );

      // Give budgeted browse decodes a couple frames while still holding thumb.
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final firstVisible = (controller.offset / 80).floor();
      final lastVisible = ((controller.offset + 600) / 80)
          .ceil()
          .clamp(0, providers.length - 1);
      final visibleLoaded = [
        for (var i = firstVisible; i <= lastVisible; i++)
          if (providers[i].loads > 0) providers[i],
      ];
      expect(visibleLoaded, isNotEmpty);

      // Completing a visible cover renders its Image while thumb is still held.
      if (!visibleLoaded.first.ready.isCompleted) {
        await visibleLoaded.first.complete(tester);
      }
      await tester.pump();
      await tester.pump();
      expect(find.byType(Image), findsAtLeastNWidgets(1));

      await gesture.up();
      while (providers.any((p) => p.loads > 0 && !p.ready.isCompleted)) {
        for (final provider in providers) {
          if (provider.loads > 0 && !provider.ready.isCompleted) {
            await provider.complete(tester);
          }
        }
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );
}

class _LayoutCounter extends SingleChildRenderObjectWidget {
  const _LayoutCounter({required this.onLayout, required super.child});
  final VoidCallback onLayout;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _LayoutCounterBox(onLayout);
}

class _LayoutCounterBox extends RenderProxyBox {
  _LayoutCounterBox(this.onLayout);
  final VoidCallback onLayout;
  @override
  void performLayout() {
    onLayout();
    super.performLayout();
  }
}
