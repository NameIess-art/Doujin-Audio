import 'dart:ui' as ui;

import 'support/test_helpers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/localization/app_language_ja.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/horizontal_edge_fade_scroll.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';

Widget _buildApp(Widget child) {
  return ProviderScope(
    overrides: [
      appLanguageProviderInstanceProvider.overrideWithValue(
        AppLanguageProvider(),
      ),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );
}

Future<void> _withPlatform(
  TargetPlatform platform,
  Future<void> Function() body,
) async {
  final previousPlatform = debugDefaultTargetPlatformOverride;
  debugDefaultTargetPlatformOverride = platform;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = previousPlatform;
  }
}

Future<(int, int, int)> _edgeMaskAlphas(
  WidgetTester tester,
  Finder wrapper,
) async {
  final mask = tester.widget<ShaderMask>(
    find.descendant(
      of: wrapper,
      matching: find.byWidgetPredicate((widget) => widget is ShaderMask),
    ),
  );
  expect(mask.blendMode, BlendMode.dstIn);
  final width = tester.getSize(wrapper).width.round();
  final result = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final bounds = Rect.fromLTWH(0, 0, width.toDouble(), 20);
    canvas.drawRect(bounds, Paint()..shader = mask.shaderCallback(bounds));
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, 20);
    final pixels = (await image.toByteData())!;
    int alpha(int x) => pixels.getUint8((10 * width + x) * 4 + 3);
    final result = (alpha(1), alpha(width ~/ 2), alpha(width - 2));
    image.dispose();
    picture.dispose();
    return result;
  });
  return result!;
}

Future<void> _pumpMarqueeFrames(WidgetTester tester, int milliseconds) async {
  for (var elapsed = 0; elapsed < milliseconds; elapsed += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  for (final paused in [true, false]) {
    testWidgets(
      'single metadata element keeps its menu bounds around text (paused: $paused)',
      (tester) async {
        await tester.pumpWidget(
          _buildApp(
            SizedBox(
              width: 360,
              child: MarqueePauseScope(
                isPaused: paused,
                child: const LibraryLikeDetailInfoLine(
                  label: 'Voice',
                  icon: Icons.record_voice_over_rounded,
                  text: 'MOMOKA',
                  style: TextStyle(fontSize: 14),
                  loading: false,
                  elementBuilder: ElementActionMenu.workCard,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final element = find.byWidgetPredicate(
          (widget) => widget is ElementActionMenu && widget.value == 'MOMOKA',
        );
        final bounds = tester.getRect(element);
        final lineBounds = tester.getRect(find.byType(LibraryLikeCardText));
        expect(bounds.width, lessThan(120));
        final blank = Offset(bounds.right + 20, bounds.center.dy);
        expect(lineBounds.contains(blank), isTrue);
        await tester.tapAt(
          blank,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsNothing);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            element,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(element);
        }
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsOneWidget);
        await tester.tapAt(const Offset(500, 500));
        await tester.pumpAndSettle();
      },
      variant: kBothPlatforms,
    );
  }

  for (final workCard in [false, true]) {
    testWidgets(
      '${workCard ? 'work card' : 'regular'} element menu freezes its marquee until dismissal',
      (tester) async {
        await _withPlatform(TargetPlatform.windows, () async {
          const title =
              'A long interactive title that keeps scrolling across the card';
          const marqueeKey = ValueKey('menu-marquee');
          const otherKey = ValueKey('other-marquee');
          const text = Text(title);
          await tester.pumpWidget(
            _buildApp(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 240,
                  child: Column(
                    children: [
                      MarqueePauseScope(
                        isPaused: false,
                        child: MarqueeText(
                          key: marqueeKey,
                          text: title,
                          pauseDuration: Duration.zero,
                          child: workCard
                              ? const ElementActionMenu.workCard(title, text)
                              : ElementActionMenu(
                                  value: title,
                                  onCopy: () {},
                                  child: text,
                                ),
                        ),
                      ),
                      const MarqueeText(
                        key: otherKey,
                        text: title,
                        pauseDuration: Duration.zero,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          final marquee = find.byKey(marqueeKey);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(500, 500));
          await mouse.moveTo(tester.getCenter(marquee));
          await tester.pump();
          await _pumpMarqueeFrames(tester, 500);
          ScrollController controllerFor(Finder finder) => tester
              .widget<SingleChildScrollView>(
                find.descendant(
                  of: finder,
                  matching: find.byType(SingleChildScrollView),
                ),
              )
              .controller!;
          final controller = controllerFor(marquee);
          final otherController = controllerFor(find.byKey(otherKey));
          final state = tester.state(marquee);
          expect(controller.offset, greaterThan(0));

          await tester.tap(
            marquee,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          final stoppedOffset = controller.offset;
          final otherOffset = otherController.offset;
          await _pumpMarqueeFrames(tester, 800);
          expect(find.text('Copy'), findsOneWidget);
          expect(controller.offset, stoppedOffset);
          expect(otherController.offset, greaterThan(otherOffset));
          expect(tester.state(marquee), same(state));

          await tester.tapAt(const Offset(500, 500));
          await _pumpMarqueeFrames(tester, 600);
          await mouse.moveTo(tester.getCenter(marquee));
          await tester.pump();
          await _pumpMarqueeFrames(tester, 500);
          expect(find.text('Copy'), findsNothing);
          expect(controllerFor(marquee).offset, greaterThan(stoppedOffset));
          await mouse.removePointer();
          await tester.pumpWidget(const SizedBox.shrink());
        });
      },
    );
  }

  testWidgets(
    'muting a page pauses a marquee at its painted offset',
    (tester) async {
      final enabled = ValueNotifier(true);
      addTearDown(enabled.dispose);
      await tester.pumpWidget(
        _buildApp(
          ValueListenableBuilder<bool>(
            valueListenable: enabled,
            builder: (context, enabled, child) =>
                TickerMode(enabled: enabled, child: child!),
            child: const Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 120,
                child: MarqueeText(
                  text: 'A title much longer than the available marquee width',
                  pauseDuration: Duration.zero,
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpMarqueeFrames(tester, 500);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      final offset = position.pixels;
      expect(offset, greaterThan(0));
      enabled.value = false;
      await tester.pump();
      await _pumpMarqueeFrames(tester, 500);
      expect(position.pixels, offset);
      enabled.value = true;
      await _pumpMarqueeFrames(tester, 400);
      expect(position.pixels, greaterThan(offset));
    },
    variant: kWindowsPlatform,
  );

  for (final singleAudio in [false, true]) {
    testWidgets(
      '${singleAudio ? 'audio' : 'work'} hover waits for scroll idle without mounting crossed marquees',
      (tester) async {
        final interaction = UiInteractionCoordinator.instance;
        interaction.resetForTest();
        addTearDown(interaction.resetForTest);
        const title = 'A long title extending well beyond the available width';
        const lines = [
          LibraryLikeInfoLineData(
            'Voice',
            'A long voice actor name extending beyond the metadata row',
            icon: Icons.record_voice_over_rounded,
          ),
        ];
        await tester.pumpWidget(
          _buildApp(
            ScrollActivityGate(
              child: Align(
                alignment: Alignment.topLeft,
                child: Column(
                  children: [
                    for (var index = 0; index < 3; index++)
                      SizedBox(
                        key: ValueKey('hover-card-$index'),
                        width: 260,
                        height: 100,
                        child: singleAudio
                            ? const LibraryLikeSingleAudioCardContent(
                                title: title,
                                lines: lines,
                              )
                            : LibraryLikeWorkCardContent(
                                title: title,
                                lines: lines,
                                coverBuilder: (width) =>
                                    SizedBox(width: width, height: 90),
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        final cards = [
          for (var index = 0; index < 3; index++)
            find.byKey(ValueKey('hover-card-$index')),
        ];
        Finder marquees(Finder card) =>
            find.descendant(of: card, matching: find.byType(MarqueeText));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(700, 500));
        await mouse.moveTo(tester.getTopLeft(cards[0]) + const Offset(10, 10));
        await tester.pump();
        final count = defaultTargetPlatform == TargetPlatform.windows ? 2 : 0;
        expect(marquees(cards[0]), findsNWidgets(count));
        final existing = tester.stateList(marquees(cards[0])).toList();
        final element = tester.element(cards[0]);
        final metrics = FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 1000,
          pixels: 100,
          viewportDimension: 600,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        );
        void start() => ScrollStartNotification(
          metrics: metrics,
          context: element,
        ).dispatch(element);
        Future<void> end() async {
          ScrollEndNotification(
            metrics: metrics,
            context: element,
          ).dispatch(element);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump();
        }

        start();
        for (final index in [1, 2, 1]) {
          await mouse.moveTo(
            tester.getTopLeft(cards[index]) + const Offset(10, 10),
          );
          await tester.pump();
          expect(marquees(cards[index]), findsNothing);
          expect(tester.stateList(marquees(cards[0])).toList(), existing);
          expect(find.byType(MarqueeText), findsNWidgets(count));
        }
        await end();
        expect(marquees(cards[0]), findsNothing);
        expect(marquees(cards[1]), findsNWidgets(count));

        start();
        await mouse.moveTo(tester.getTopLeft(cards[2]) + const Offset(10, 10));
        await mouse.moveTo(const Offset(700, 500));
        await tester.pump();
        await end();
        expect(find.byType(MarqueeText), findsNothing);
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'scroll boundaries do not rebuild mounted marquee text',
    (tester) async {
      final interaction = UiInteractionCoordinator.instance;
      interaction.resetForTest();
      addTearDown(interaction.resetForTest);
      var observerBuilds = 0;
      await tester.pumpWidget(
        _buildApp(
          ScrollActivityGate(
            child: Column(
              children: [
                Builder(
                  builder: (context) {
                    ScrollActivityGate.isScrollingOf(context);
                    observerBuilds++;
                    return const SizedBox.shrink();
                  },
                ),
                for (var i = 0; i < 20; i++)
                  SizedBox(
                    width: 120,
                    height: 20,
                    child: MarqueeText(text: 'Long scrolling metadata $i'),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      var marqueeBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (element.widget is MarqueeText) marqueeBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      final element = tester.element(find.byType(MarqueeText).first);
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 100,
        pixels: 0,
        viewportDimension: 100,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(
        metrics: metrics,
        context: element,
      ).dispatch(element);
      await tester.pump();
      expect(interaction.isInteracting, isTrue);
      ScrollEndNotification(
        metrics: metrics,
        context: element,
      ).dispatch(element);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(observerBuilds, 3);
      expect(marqueeBuilds, 0);
      debugPrint(
        'MARQUEE_SCROLL_BOUNDARIES mounted=20 rebuilds=$marqueeBuilds',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'fitting card text creates no horizontal scrollable',
    (tester) async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 300,
            child: LibraryLikeCardText(
              text: 'Short metadata',
              style: TextStyle(fontSize: 14),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Short metadata'), findsOneWidget);
      expect(find.byType(Scrollable), findsNothing);
      expect(find.byType(HorizontalEdgeFadeScroll), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'card text stays truncated after narrowing or increasing text scale',
    (tester) async {
      var width = 600.0;
      var scale = 1.0;
      late StateSetter update;
      await tester.pumpWidget(
        _buildApp(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: MarqueePauseScope(
                  isPaused: true,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      child: const LibraryLikeCardText(
                        text: 'An accessible metadata title',
                        style: TextStyle(fontSize: 14),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Scrollable), findsNothing);

      for (final dimensions in [(120.0, 1.0), (600.0, 3.0)]) {
        update(() {
          width = dimensions.$1;
          scale = dimensions.$2;
        });
        await tester.pumpAndSettle();
        expect(find.byType(Scrollable), findsNothing);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(LibraryLikeCardText),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isTrue);
        final before = tester.getTopLeft(
          find.text('An accessible metadata title'),
        );
        await tester.drag(
          find.byType(LibraryLikeCardText),
          const Offset(-60, 0),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('An accessible metadata title')),
          before,
        );
      }

      update(() {
        width = 600;
        scale = 1;
      });
      await tester.pumpAndSettle();
      expect(find.byType(Scrollable), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'scrolling forty cards creates no horizontal viewports for short metadata',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _buildApp(
          ScrollActivityGate(
            child: ListView.builder(
              controller: controller,
              cacheExtent: 120,
              itemExtent: LibraryLikeCardMetrics.rootTileHeight,
              itemCount: 40,
              itemBuilder: (context, index) => Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 500,
                  child: LibraryLikeWorkCardContent(
                    key: ValueKey('short-card-$index'),
                    title: 'Work $index',
                    lines: const [
                      LibraryLikeInfoLineData(
                        'Voice',
                        'Voice',
                        icon: Icons.record_voice_over_rounded,
                      ),
                      LibraryLikeInfoLineData(
                        'Circle',
                        'Circle',
                        icon: Icons.storefront_outlined,
                      ),
                      LibraryLikeInfoLineData(
                        'Tags',
                        '#ASMR',
                        icon: Icons.local_offer_rounded,
                      ),
                    ],
                    coverBuilder: (width) => SizedBox(width: width, height: 90),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      void expectOnlyVerticalScrolling() {
        expect(find.byType(Scrollable), findsOneWidget);
        expect(
          tester.state<ScrollableState>(find.byType(Scrollable)).position.axis,
          Axis.vertical,
        );
        final cards = find.byType(LibraryLikeWorkCardContent);
        expect(cards, findsWidgets);
        expect(cards.evaluate().length, lessThan(40));
      }

      expectOnlyVerticalScrolling();
      for (final delta in [-600.0, -1200.0, 900.0]) {
        final previousOffset = controller.offset;
        await tester.drag(find.byType(ListView), Offset(0, delta));
        await tester.pumpAndSettle();
        expect(
          controller.offset,
          delta < 0 ? greaterThan(previousOffset) : lessThan(previousOffset),
        );
        expectOnlyVerticalScrolling();
      }
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final sample in [
    (scale: 1.0, rows: 3),
    (scale: 2.0, rows: 3),
    (scale: 1.0, rows: 4),
  ]) {
    testWidgets(
      'work card keeps metadata within its cover and truncates text (${sample.scale}, ${sample.rows} rows)',
      (tester) async {
        final title = 'A long overflowing work title ' * 12;
        await tester.pumpWidget(
          _buildApp(
            MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(sample.scale)),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300,
                  child: LibraryLikeWorkCardContent(
                    title: title,
                    lines: [
                      for (var i = 0; i < sample.rows; i++)
                        LibraryLikeInfoLineData(
                          'Metadata $i',
                          'Value $i',
                          icon: Icons.info_outline,
                        ),
                      const LibraryLikeInfoLineData(
                        'Release',
                        '2026-10-09',
                        icon: Icons.calendar_today_rounded,
                        isSecondary: true,
                      ),
                    ],
                    coverBuilder: (width) => SizedBox(width: width, height: 90),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byType(LibraryLikeWorkCardContent);
        final bounds = tester.getRect(card);
        expect(bounds.height, LibraryLikeCardMetrics.contentHeight);
        for (var i = 0; i < sample.rows; i++) {
          final value = tester.getRect(find.text('Value $i'));
          expect(value.top, greaterThanOrEqualTo(bounds.top));
          expect(value.bottom, lessThanOrEqualTo(bounds.bottom + 0.01));
        }
        final footer = tester.getRect(find.text('2026-10-09'));
        expect(footer.bottom, closeTo(bounds.bottom, 0.01));
        expect(
          find.descendant(of: card, matching: find.byType(Scrollable)),
          findsNothing,
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(title),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'edge fade uses an external controller for drag and Windows wheel scrolling',
    (tester) async {
      final controller = ScrollController(keepScrollOffset: false);
      addTearDown(controller.dispose);
      const fadeKey = ValueKey('external-controller-edge-fade');
      await tester.pumpWidget(
        _buildApp(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 120,
              child: HorizontalEdgeFadeScroll(
                key: fadeKey,
                controller: controller,
                builder: (value) {
                  expect(value, same(controller));
                  return SingleChildScrollView(
                    controller: value,
                    scrollDirection: Axis.horizontal,
                    child: const SizedBox(width: 600, height: 20),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(fadeKey), const Offset(-60, 0));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      if (defaultTargetPlatform == TargetPlatform.windows) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byKey(fadeKey)),
            scrollDelta: const Offset(0, 60),
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(0));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(controller.hasClients, isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'card text starts at the beginning when rows enter a scrolled list',
    (tester) async {
      final verticalController = ScrollController();
      addTearDown(verticalController.dispose);
      await tester.pumpWidget(
        _buildApp(
          ListView.builder(
            key: const PageStorageKey('marquee-list'),
            controller: verticalController,
            cacheExtent: 0,
            itemExtent: 140,
            itemCount: 30,
            itemBuilder: (context, index) => MarqueePauseScope(
              isPaused: true,
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: 300,
                  child: LibraryLikeWorkCardContent(
                    title:
                        'A long work title for row $index that exceeds the available width',
                    lines: const [
                      LibraryLikeInfoLineData(
                        'Voice',
                        'Voice actor one and voice actor two with a long display name',
                        icon: Icons.record_voice_over_rounded,
                      ),
                      LibraryLikeInfoLineData(
                        'Tags',
                        '#ASMR #Sleep #A_very_long_tag #Another_very_long_tag',
                        icon: Icons.local_offer_rounded,
                      ),
                    ],
                    coverBuilder: (width) => SizedBox(width: width, height: 90),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      verticalController.jumpTo(1000);
      await tester.pump();
      await tester.pump();
      final rows = find.byType(LibraryLikeCardText);
      expect(rows, findsWidgets);
      expect(
        find.descendant(of: rows, matching: find.byType(Scrollable)),
        findsNothing,
      );
      expect(verticalController.offset, 1000);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final singleAudio in [false, true]) {
    testWidgets(
      '${singleAudio ? 'audio' : 'work'} card hovers on Windows without manual text scrolling',
      (tester) async {
        const title =
            'A long title that extends far beyond the visible card width';
        const voice =
            'A voice actor display name that is far wider than the row';
        const lines = [
          LibraryLikeInfoLineData(
            'Voice',
            voice,
            icon: Icons.record_voice_over_rounded,
          ),
        ];
        final ticking = ValueNotifier(true);
        addTearDown(ticking.dispose);
        await tester.pumpWidget(
          _buildApp(
            ValueListenableBuilder<bool>(
              valueListenable: ticking,
              builder: (context, enabled, child) =>
                  TickerMode(enabled: enabled, child: child!),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 260,
                  child: singleAudio
                      ? const LibraryLikeSingleAudioCardContent(
                          title: title,
                          lines: lines,
                        )
                      : LibraryLikeWorkCardContent(
                          title: title,
                          lines: lines,
                          coverBuilder: (width) =>
                              SizedBox(width: width, height: 90),
                        ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byType(
          singleAudio
              ? LibraryLikeSingleAudioCardContent
              : LibraryLikeWorkCardContent,
        );
        final before = tester.getTopLeft(find.text(title));
        expect(find.byType(Scrollable), findsNothing);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(700, 500));
        await mouse.moveTo(tester.getTopLeft(card) + const Offset(10, 10));
        await tester.pump();
        await _pumpMarqueeFrames(tester, 500);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          final positions = tester
              .stateList<ScrollableState>(find.byType(Scrollable))
              .map((state) => state.position)
              .toList();
          expect(positions.length, 2);
          for (final position in positions) {
            expect(position.pixels, greaterThan(0));
          }
          // Freeze animation to measure input independently of ticker progress.
          ticking.value = false;
          await tester.pump();
          await tester.pump();
          final frozen = tester
              .stateList<ScrollableState>(find.byType(Scrollable))
              .map((state) => state.position)
              .toList();
          expect(frozen.length, 2);
          final offsets = frozen.map((position) => position.pixels).toList();
          final line = find.byType(LibraryLikeCardText).first;
          await tester.dragFrom(tester.getCenter(line), const Offset(-70, 0));
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(line),
              scrollDelta: const Offset(0, 60),
            ),
          );
          await tester.pump();
          expect(frozen.map((position) => position.pixels).toList(), offsets);
        } else {
          await tester.drag(find.text(title), const Offset(-70, 0));
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(find.text(title)), before);
          expect(find.byType(Scrollable), findsNothing);
        }
        await mouse.moveTo(const Offset(700, 500));
        await tester.pumpAndSettle();
        expect(find.byType(Scrollable), findsNothing);
        expect(find.byType(MarqueeText), findsNothing);
        for (final text in [title, voice]) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(text),
              matching: find.byType(RichText),
            ),
          );
          expect(paragraph.didExceedMaxLines, isTrue);
          expect(paragraph.overflow, TextOverflow.ellipsis);
        }
        await mouse.removePointer();
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'Windows marquee moves at 30px per second, pauses and eases back',
    (tester) async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 120,
            child: MarqueeText(
              text: 'A long marquee text that overflows',
              edgePadding: 0,
            ),
          ),
        ),
      );
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      await _pumpMarqueeFrames(tester, 1000);
      expect(position.pixels, 0);
      await _pumpMarqueeFrames(tester, 1200);
      expect(position.pixels, greaterThan(0));
      final before = position.pixels;
      await _pumpMarqueeFrames(tester, 500);
      expect(position.pixels - before, closeTo(15, 0.5));
      final edges = await _edgeMaskAlphas(tester, find.byType(MarqueeText));
      expect(edges.$1, lessThan(edges.$2));
      expect(edges.$3, lessThan(edges.$2));
      for (
        var frame = 0;
        frame < 300 && position.pixels < position.maxScrollExtent;
        frame++
      ) {
        final previous = position.pixels;
        await tester.pump(const Duration(milliseconds: 100));
        expect(position.pixels, greaterThanOrEqualTo(previous));
      }
      expect(position.pixels, position.maxScrollExtent);
      await _pumpMarqueeFrames(tester, 1000);
      expect(position.pixels, position.maxScrollExtent);
      for (var frame = 0; frame < 10 && position.pixels > 0; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(position.pixels, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'zero-pause marquee returns smoothly instead of jumping to the start',
    (tester) async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 100,
            child: MarqueeText(
              text: 'This title is wider than the viewport',
              pauseDuration: Duration.zero,
              scrollSpeed: 2000,
            ),
          ),
        ),
      );
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      await tester.pump(const Duration(seconds: 1));
      expect(position.pixels, position.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 120));
      expect(position.pixels, inExclusiveRange(0, position.maxScrollExtent));
      await tester.pump(const Duration(milliseconds: 240));
      expect(position.pixels, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows marquee stops cleanly when long text becomes short',
    (tester) async {
      var text = 'A very long marquee value that needs to keep scrolling';
      late StateSetter update;
      await tester.pumpWidget(
        _buildApp(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return SizedBox(width: 120, child: MarqueeText(text: text));
            },
          ),
        ),
      );
      await tester.pump();
      await _pumpMarqueeFrames(tester, 3000);
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(0),
      );
      update(() => text = 'Short');
      await tester.pump();
      await _pumpMarqueeFrames(tester, 3000);
      expect(find.text('Short'), findsOneWidget);
      expect(find.byType(Scrollable), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows marquee respects hidden pages reduced motion and pause scopes',
    (tester) async {
      var visible = true;
      var reducedMotion = false;
      var scopePaused = false;
      late StateSetter update;
      await tester.pumpWidget(
        _buildApp(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return MediaQuery(
                data: MediaQueryData(disableAnimations: reducedMotion),
                child: TickerMode(
                  enabled: visible,
                  child: MarqueePauseScope(
                    isPaused: scopePaused,
                    child: const SizedBox(
                      width: 120,
                      child: MarqueeText(
                        text:
                            'A very long marquee value that needs to keep scrolling',
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      await _pumpMarqueeFrames(tester, 3000);
      expect(position.pixels, greaterThan(0));
      for (var mode = 0; mode < 3; mode++) {
        final offsetBeforePause = position.pixels;
        update(() {
          visible = mode != 0;
          reducedMotion = mode == 1;
          scopePaused = mode == 2;
        });
        await tester.pump();
        await _pumpMarqueeFrames(tester, 3000);
        // TickerMode pauses offstage marquees in place; reduced motion and
        // scroll/pause scopes reset back to the start.
        expect(
          position.pixels,
          mode == 0 ? offsetBeforePause : 0,
          reason: 'Pause mode $mode',
        );
        update(() {
          visible = true;
          reducedMotion = false;
          scopePaused = false;
        });
        await tester.pump();
        await _pumpMarqueeFrames(tester, 3000);
        expect(position.pixels, greaterThan(0));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows marquee pauses resets and resumes with vertical scrolling',
    (tester) async {
      final interaction = UiInteractionCoordinator.instance;
      interaction.resetForTest();
      addTearDown(interaction.resetForTest);
      await tester.pumpWidget(
        _buildApp(
          const ScrollActivityGate(
            idleDelay: Duration(seconds: 3),
            child: SizedBox(
              width: 120,
              child: MarqueeText(
                text: 'A very long marquee value that needs to keep scrolling',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      await _pumpMarqueeFrames(tester, 3000);
      expect(position.pixels, greaterThan(0));
      final element = tester.element(find.byType(MarqueeText));
      ScrollStartNotification(
        metrics: FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 100,
          pixels: 0,
          viewportDimension: 100,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        ),
        context: element,
      ).dispatch(element);
      await tester.pump();
      await _pumpMarqueeFrames(tester, 2000);
      expect(position.pixels, 0);
      ScrollEndNotification(
        metrics: FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 100,
          pixels: 0,
          viewportDimension: 100,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        ),
        context: element,
      ).dispatch(element);
      await _pumpMarqueeFrames(tester, 6000);
      expect(position.pixels, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets(
      'edge fade follows visible content in $direction',
      (tester) async {
        const fadeKey = ValueKey('sample-edge-fade');
        late ScrollController controller;
        await tester.pumpWidget(
          _buildApp(
            Directionality(
              textDirection: direction,
              child: SizedBox(
                width: 120,
                child: HorizontalEdgeFadeScroll(
                  key: fadeKey,
                  builder: (value) {
                    controller = value;
                    return SingleChildScrollView(
                      controller: value,
                      scrollDirection: Axis.horizontal,
                      child: const SizedBox(width: 600, height: 20),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final wrapper = find.byKey(fadeKey);
        final start = await _edgeMaskAlphas(tester, wrapper);
        expect(start.$2, 255);
        expect(direction == TextDirection.ltr ? start.$1 : start.$3, 255);
        expect(
          direction == TextDirection.ltr ? start.$3 : start.$1,
          lessThan(100),
        );
        controller.jumpTo(controller.position.maxScrollExtent / 2);
        await tester.pumpAndSettle();
        final middle = await _edgeMaskAlphas(tester, wrapper);
        expect(middle.$1, lessThan(100));
        expect(middle.$2, 255);
        expect(middle.$3, lessThan(100));
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();
        final end = await _edgeMaskAlphas(tester, wrapper);
        expect(direction == TextDirection.ltr ? end.$3 : end.$1, 255);
        expect(direction == TextDirection.ltr ? end.$1 : end.$3, lessThan(100));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('edge fade updates when content and viewport change', (
    tester,
  ) async {
    const fadeKey = ValueKey('resizing-edge-fade');
    var viewportWidth = 120.0;
    var contentWidth = 60.0;
    late StateSetter update;
    late ScrollController scrollController;
    await tester.pumpWidget(
      _buildApp(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return SizedBox(
              width: viewportWidth,
              child: HorizontalEdgeFadeScroll(
                key: fadeKey,
                builder: (controller) {
                  scrollController = controller;
                  return SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: contentWidth, height: 20),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final wrapper = find.byKey(fadeKey);
    expect(await _edgeMaskAlphas(tester, wrapper), (255, 255, 255));
    update(() => contentWidth = 600);
    await tester.pumpAndSettle();
    expect((await _edgeMaskAlphas(tester, wrapper)).$3, lessThan(100));
    scrollController.jumpTo(scrollController.position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    final middle = await _edgeMaskAlphas(tester, wrapper);
    expect(middle.$1, lessThan(100));
    expect(middle.$3, lessThan(100));
    update(() => viewportWidth = 700);
    await tester.pumpAndSettle();
    expect(await _edgeMaskAlphas(tester, wrapper), (255, 255, 255));
    update(() => viewportWidth = 120);
    await tester.pumpAndSettle();
    expect((await _edgeMaskAlphas(tester, wrapper)).$3, lessThan(100));
    update(() => contentWidth = 60);
    await tester.pumpAndSettle();
    expect(await _edgeMaskAlphas(tester, wrapper), (255, 255, 255));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'edge fade paints only overflowing edges and retains its scroll position',
    (tester) async {
      const boundaryKey = ValueKey('painted-edge-fade');
      var contentWidth = 120.0;
      late StateSetter update;
      late ScrollController controller;
      await tester.pumpWidget(
        _buildApp(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  height: 20,
                  child: HorizontalEdgeFadeScroll(
                    builder: (value) {
                      controller = value;
                      return SingleChildScrollView(
                        controller: value,
                        scrollDirection: Axis.horizontal,
                        child: ColoredBox(
                          color: Colors.white,
                          child: SizedBox(width: contentWidth, height: 20),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final position = controller.position;
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
      final mask = tester.renderObject<RenderShaderMask>(
        find.byWidgetPredicate((widget) => widget is ShaderMask),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      Future<(int, int, int)> paintedAlphas() async {
        final result = await tester.runAsync(() async {
          final image = await boundary.toImage();
          final pixels = (await image.toByteData())!;
          int alpha(int x) => pixels.getUint8((10 * image.width + x) * 4 + 3);
          final result = (alpha(1), alpha(60), alpha(118));
          image.dispose();
          return result;
        });
        return result!;
      }

      expect(mask.layer, isNull);
      expect(await paintedAlphas(), (255, 255, 255));
      update(() => contentWidth = 600);
      await tester.pumpAndSettle();
      expect(mask.layer, isA<ShaderMaskLayer>());
      final start = await paintedAlphas();
      expect(start.$1, 255);
      expect(start.$2, 255);
      expect(start.$3, lessThan(100));
      controller.jumpTo(240);
      await tester.pumpAndSettle();
      expect(controller.position, same(position));
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)),
        same(scrollable),
      );
      expect(controller.offset, 240);
      final middle = await paintedAlphas();
      expect(middle.$1, lessThan(100));
      expect(middle.$2, 255);
      expect(middle.$3, lessThan(100));
      controller.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final end = await paintedAlphas();
      expect(end.$1, lessThan(100));
      expect(end.$3, 255);
      update(() => contentWidth = 120);
      await tester.pumpAndSettle();
      expect(controller.position, same(position));
      expect(controller.offset, 0);
      expect(mask.layer, isNull);
      expect(await paintedAlphas(), (255, 255, 255));
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'fractional viewport edges do not leak unmasked pixels',
    (tester) async {
      final boundaryKey = GlobalKey();
      final controller = ScrollController(initialScrollOffset: 20);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _buildApp(
          RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: 130,
              height: 20,
              child: Stack(
                children: [
                  Positioned(
                    left: 4.4,
                    width: 120.2,
                    height: 20,
                    child: HorizontalEdgeFadeScroll(
                      controller: controller,
                      builder: (controller) => SingleChildScrollView(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.antiAlias,
                        child: const ColoredBox(
                          color: Colors.white,
                          child: SizedBox(width: 600, height: 20),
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
      await tester.pumpAndSettle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      await tester.runAsync(() async {
        for (final scale in [1.0, 1.25, 1.5, 2.0]) {
          final image = await boundary.toImage(pixelRatio: scale);
          final pixels = (await image.toByteData())!;
          int alpha(int x) =>
              pixels.getUint8(((10 * scale).floor() * image.width + x) * 4 + 3);
          expect(alpha((64 * scale).floor()), 255);
          for (final x in [(4.4 * scale).floor(), (124.6 * scale).floor()]) {
            expect(alpha(x), lessThan(40), reason: 'column $x at scale $scale');
          }
          image.dispose();
        }
      });
    },
    variant: kWindowsPlatform,
  );

  testWidgets('top page header can render marquee title', (tester) async {
    await tester.pumpWidget(
      _buildApp(
        const TopPageHeader(
          title: 'プレイリスト',
          marqueeTitle: true,
          useSafeAreaTop: false,
        ),
      ),
    );

    final marquee = tester.widget<MarqueeText>(find.byType(MarqueeText).first);
    expect(marquee.text, 'プレイリスト');
    expect(marquee.edgePadding, 2);
  });

  testWidgets('top page header always renders a stable page title', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildApp(
        const TopPageHeader(title: 'Local library', useSafeAreaTop: false),
      ),
    );

    expect(find.text('Local library'), findsOneWidget);
    expect(find.text('Loading…'), findsNothing);
  });

  testWidgets('marquee text forwards custom edge padding', (tester) async {
    await _withPlatform(TargetPlatform.windows, () async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 120,
            child: MarqueeText(text: 'long text', edgePadding: 3),
          ),
        ),
      );

      final scrollView = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scrollView.padding, const EdgeInsets.symmetric(horizontal: 3));
    });
  });

  testWidgets('android marquee text renders static text', (tester) async {
    await _withPlatform(TargetPlatform.android, () async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 120,
            child: MarqueeText(text: 'long text', edgePadding: 3),
          ),
        ),
      );

      expect(find.byType(SingleChildScrollView), findsNothing);
      final text = tester.widget<Text>(find.text('long text'));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
    });
  });

  testWidgets('android forced marquee still renders static text', (
    tester,
  ) async {
    await _withPlatform(TargetPlatform.android, () async {
      await tester.pumpWidget(
        _buildApp(
          const SizedBox(
            width: 40,
            child: MarqueeText(
              text: 'A very long text that should scroll',
              forceMarquee: true,
            ),
          ),
        ),
      );

      expect(find.byType(SingleChildScrollView), findsNothing);
      final text = tester.widget<Text>(
        find.text('A very long text that should scroll'),
      );
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
    });
  });

  testWidgets('library detail title is an icon with a localized tooltip', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildApp(
        const Material(
          child: SizedBox(
            width: 220,
            child: LibraryLikeDetailInfoLine(
              label: 'Circle',
              icon: Icons.groups_rounded,
              text: 'Label value',
              style: TextStyle(fontSize: 10),
              loading: false,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Circle'), findsNothing);
    expect(find.byIcon(Icons.groups_rounded), findsOneWidget);
    expect(find.byTooltip('Circle'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is MarqueeText && widget.text == 'Circle',
      ),
      findsNothing,
    );
  });

  testWidgets('library detail multiline text does not reserve blank rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildApp(
        const Material(
          child: SizedBox(
            width: 220,
            child: LibraryLikeDetailInfoLine(
              label: 'Tags',
              icon: Icons.sell_rounded,
              text: 'ASMR',
              style: TextStyle(fontSize: 10),
              loading: false,
              lines: 4,
              enableMarquee: false,
            ),
          ),
        ),
      ),
    );

    final size = tester.getSize(find.byType(LibraryLikeDetailInfoLine));
    expect(size.height, lessThan(24));
  });

  testWidgets('search hint marquee can fill available width', (tester) async {
    final hint = appLanguageJa['asmr_search_hint']!;

    await tester.pumpWidget(
      _buildApp(
        SizedBox(
          width: 220,
          height: 18,
          child: MarqueeText(text: hint, edgePadding: 0),
        ),
      ),
    );

    final size = tester.getSize(
      find.byWidgetPredicate(
        (widget) => widget is MarqueeText && widget.text == hint,
      ),
    );
    expect(size.width, 220);
  });

  testWidgets(
    'card title and metadata only show the available range on both platforms',
    (tester) async {
      const title =
          'A very long work title\nthat extends far beyond the cover card';
      const voice =
          'Voice actor one and voice actor two with a long display name';
      const tags = '#ASMR #Sleep #A_very_long_tag #Another_very_long_tag';
      const circle = 'A very long circle name that exceeds the card width';
      await tester.pumpWidget(
        _buildApp(
          SizedBox(
            width: 260,
            child: LibraryLikeWorkCardContent(
              title: title,
              lines: const [
                LibraryLikeInfoLineData(
                  'Voice',
                  voice,
                  icon: Icons.record_voice_over_rounded,
                ),
                LibraryLikeInfoLineData(
                  'Circle',
                  circle,
                  icon: Icons.storefront_outlined,
                ),
                LibraryLikeInfoLineData(
                  'Tags',
                  tags,
                  icon: Icons.local_offer_rounded,
                ),
              ],
              coverBuilder: (_) => const SizedBox(width: 120, height: 90),
            ),
          ),
        ),
      );
      await _pumpMarqueeFrames(tester, 3000);
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      for (final value in [title, voice, circle, tags]) {
        final line = find.byWidgetPredicate(
          (widget) => widget is LibraryLikeCardText && widget.text == value,
        );
        expect(
          find.descendant(of: line, matching: find.byType(Scrollable)),
          findsNothing,
        );
        final before = tester.getTopLeft(line);
        await tester.drag(line, const Offset(-70, 0));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(line), before);
        final text = tester.widget<Text>(
          find.text(value.replaceAll('\n', ' ')),
        );
        expect(text.maxLines, 1);
        expect(text.softWrap, isFalse);
        expect(text.overflow, TextOverflow.ellipsis);
      }
      expect(find.byType(MarqueeText), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('windows marquee resumes after vertical scrolling becomes idle', (
    tester,
  ) async {
    await _withPlatform(TargetPlatform.windows, () async {
      const marqueeKey = ValueKey('resuming_marquee');
      await tester.pumpWidget(
        _buildApp(
          const ScrollActivityGate(
            idleDelay: Duration(milliseconds: 10),
            child: SizedBox(
              width: 80,
              height: 20,
              child: MarqueeText(
                key: marqueeKey,
                text: 'A very long information value that must scroll',
                pauseDuration: Duration(milliseconds: 1),
                scrollSpeed: 100,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2));

      final element = tester.element(find.byKey(marqueeKey));
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 100,
        pixels: 0,
        viewportDimension: 100,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(
        metrics: metrics,
        context: element,
      ).dispatch(element);
      await tester.pump();
      expect(find.byType(SingleChildScrollView), findsOneWidget);

      ScrollEndNotification(
        metrics: metrics,
        context: element,
      ).dispatch(element);
      await tester.pump(const Duration(milliseconds: 12));
      await tester.pump();
      expect(find.byType(SingleChildScrollView), findsOneWidget);

      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final scrollView = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scrollView.controller!.offset, greaterThan(0));
    });
  });

  testWidgets(
    'windows interactive work card metadata stays static until hovered while supporting direct right-click',
    (tester) async {
      await _withPlatform(TargetPlatform.windows, () async {
        const cardKey = ValueKey('interactive-marquee-card');
        await tester.pumpWidget(
          _buildApp(
            ScrollActivityGate(
              child: SizedBox(
                width: 280,
                child: LibraryLikeWorkCardContent(
                  key: cardKey,
                  title:
                      'A very long work title that overflows the card viewport width',
                  elementBuilder: ElementActionMenu.workCard,
                  lines: const [
                    LibraryLikeInfoLineData(
                      'Voice',
                      'Actor Alpha, Actor Beta, Actor Gamma',
                      icon: Icons.record_voice_over_rounded,
                      elements: [
                        (text: 'Actor Alpha', value: 'Actor Alpha'),
                        (text: 'Actor Beta', value: 'Actor Beta'),
                        (text: 'Actor Gamma', value: 'Actor Gamma'),
                      ],
                      separator: ', ',
                    ),
                    LibraryLikeInfoLineData(
                      'Tags',
                      '#TagOne #TagTwo #TagThree #TagFour #TagFive',
                      icon: Icons.local_offer_rounded,
                      elements: [
                        (text: '#TagOne', value: 'TagOne'),
                        (text: '#TagTwo', value: 'TagTwo'),
                        (text: '#TagThree', value: 'TagThree'),
                        (text: '#TagFour', value: 'TagFour'),
                        (text: '#TagFive', value: 'TagFive'),
                      ],
                      separator: ' ',
                    ),
                  ],
                  coverBuilder: (width) => SizedBox(width: width, height: 90),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(MarqueeText), findsNothing);
        expect(find.byType(SingleChildScrollView), findsNothing);

        await tester.tap(
          find.text('#TagOne'),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsOneWidget);

        await tester.tapAt(const Offset(500, 500));
        await tester.pumpAndSettle();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.moveTo(tester.getCenter(find.byKey(cardKey)));
        await tester.pump();
        expect(find.byType(MarqueeText), findsNWidgets(3));
        await _pumpMarqueeFrames(tester, 500);
        final marquees = tester.stateList(find.byType(MarqueeText)).toList();
        final controllers = tester
            .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
            .map((view) => view.controller!)
            .toList();
        for (final controller in controllers) {
          controller.jumpTo(10);
        }
        final offsets = controllers.map((controller) => controller.offset).toList();
        expect(offsets.any((offset) => offset > 0), isTrue);
        final cardBounds = tester.getRect(find.byKey(cardKey));
        final visibleElement = tester
            .elementList(find.byType(ElementActionMenu))
            .map((element) => tester.getRect(find.byWidget(element.widget)))
            .map((bounds) => bounds.intersect(cardBounds))
            .firstWhere((bounds) => bounds.width > 10 && bounds.height > 10);
        await tester.tapAt(
          visibleElement.center,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await mouse.moveTo(const Offset(500, 500));
        await _pumpMarqueeFrames(tester, 800);
        expect(find.text('Copy'), findsOneWidget);
        expect(controllers.map((controller) => controller.offset), offsets);
        expect(tester.stateList(find.byType(MarqueeText)).toList(), marquees);
        final resumePoint = cardBounds.centerLeft + const Offset(10, 0);
        await mouse.moveTo(resumePoint);
        await tester.tapAt(resumePoint, kind: PointerDeviceKind.mouse);
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.stateList(find.byType(MarqueeText)).toList(), marquees);
          for (var index = 0; index < controllers.length; index++) {
            expect(controllers[index].offset, greaterThanOrEqualTo(offsets[index]));
          }
        }
        expect(find.text('Copy'), findsNothing);
        expect(controllers.first.offset, greaterThan(offsets.first));
        await mouse.removePointer();
      });
    },
  );

  testWidgets('scroll activity gate can track a nested scrollable', (
    tester,
  ) async {
    const nestedListKey = ValueKey('nested_scroll_list');
    final coordinator = UiInteractionCoordinator.instance;

    await tester.pumpWidget(
      _buildApp(
        ScrollActivityGate(
          idleDelay: const Duration(milliseconds: 10),
          maxNotificationDepth: 1,
          child: SizedBox(
            height: 160,
            child: PageView(
              physics: const NeverScrollableScrollPhysics(),
              children: [
                ListView.builder(
                  key: nestedListKey,
                  itemExtent: 40,
                  itemCount: 20,
                  itemBuilder: (_, index) => Text('Item $index'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(coordinator.isInteracting, isFalse);
    await tester.drag(find.byKey(nestedListKey), const Offset(0, -120));
    await tester.pump();

    expect(coordinator.isInteracting, isTrue);
    await tester.pump(const Duration(milliseconds: 180));
    expect(coordinator.isInteracting, isFalse);
  });
}
