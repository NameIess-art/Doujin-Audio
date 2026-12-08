import 'support/test_helpers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart'
    show AppButtonPointerRegion;
import 'package:doujin_audio/features/library/presentation/work_detail_metadata.dart';
import 'package:doujin_audio/core/widgets/horizontal_edge_fade_scroll.dart';

Future<List<int>> _pixel(
  WidgetTester tester,
  GlobalKey capture,
  Offset globalPoint,
) async => (await tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(capture),
  );
  final point = boundary.globalToLocal(globalPoint);
  final image = await boundary.toImage();
  final bytes = (await image.toByteData())!;
  final offset = (point.dy.floor() * image.width + point.dx.floor()) * 4;
  final result = bytes.buffer
      .asUint8List(bytes.offsetInBytes + offset, 4)
      .toList();
  image.dispose();
  return result;
}))!;

void main() {
  for (final scenario in [
    (name: 'top left', rect: const Rect.fromLTWH(12, 12, 80, 28)),
    (name: 'top right', rect: const Rect.fromLTWH(298, 12, 80, 28)),
    (name: 'bottom left', rect: const Rect.fromLTWH(12, 660, 80, 28)),
    (name: 'bottom right', rect: const Rect.fromLTWH(298, 660, 80, 28)),
    (name: 'wide row', rect: const Rect.fromLTWH(12, 320, 366, 28)),
    (name: 'tall left row', rect: const Rect.fromLTWH(12, 12, 80, 676)),
    (name: 'tall right row', rect: const Rect.fromLTWH(298, 12, 80, 676)),
    (name: 'work card', rect: const Rect.fromLTWH(160, 320, 80, 28)),
    (name: 'oversized row', rect: const Rect.fromLTWH(12, 12, 366, 676)),
  ]) {
    testWidgets(
      'element menu avoids its ${scenario.name} source inside an offset pane',
      (tester) async {
        setTestViewport(tester, const Size(800, 800));
        var copies = 0;
        const elementKey = ValueKey('corner-menu-source');
        const child = SizedBox.expand(key: elementKey, child: Text('Tag'));
        final workCard = scenario.name == 'work card';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 60,
                    top: 40,
                    width: 390,
                    height: 700,
                    child: Navigator(
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          body: Stack(
                            children: [
                              Positioned.fromRect(
                                rect: scenario.rect,
                                child: workCard
                                    ? const ElementActionMenu.workCard(
                                        'Tag',
                                        child,
                                      )
                                    : ElementActionMenu(
                                        value: 'Tag',
                                        onCopy: () => copies++,
                                        child: child,
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final source = find.byKey(elementKey);
        final itemRect = tester.getRect(source);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            source,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(source);
        }
        await tester.pumpAndSettle();
        final card = find
            .ancestor(of: find.text('Copy'), matching: find.byType(ClipRRect))
            .first;
        final menuRect = tester.getRect(card);
        expect(menuRect.left, greaterThanOrEqualTo(70));
        expect(menuRect.right, lessThanOrEqualTo(440));
        expect(menuRect.top, greaterThanOrEqualTo(48));
        expect(menuRect.bottom, lessThanOrEqualTo(732));
        if (scenario.name != 'oversized row') {
          expect(menuRect.overlaps(itemRect), isFalse);
          expect(
            [
              (menuRect.top - itemRect.bottom - 4).abs(),
              (itemRect.top - menuRect.bottom - 4).abs(),
              (menuRect.left - itemRect.right - 4).abs(),
              (itemRect.left - menuRect.right - 4).abs(),
            ].any((gap) => gap < 0.01),
            isTrue,
          );
        } else {
          // With no free side, move to a pane edge to minimize overlap.
          expect(menuRect.overlaps(itemRect), isTrue);
          expect(
            menuRect.left == 70 ||
                menuRect.right == 440 ||
                menuRect.top == 48 ||
                menuRect.bottom == 732,
            isTrue,
          );
        }
        if (workCard) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tap(find.text('Copy'));
        }
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsNothing);
        expect(copies, workCard ? 0 : 1);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'ElementActionMenu.workCard omits Focus, CallbackShortcuts, and AppButtonPointerRegion',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: ElementActionMenu.workCard('Tag', Text('#Tag')),
            ),
          ),
        ),
      );
      final region = find.byType(ElementActionMenu);
      expect(
        find.descendant(of: region, matching: find.byType(Focus)),
        findsNothing,
      );
      expect(
        find.descendant(of: region, matching: find.byType(CallbackShortcuts)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: region,
          matching: find.byType(AppButtonPointerRegion),
        ),
        findsNothing,
      );
    },
    variant: kBothPlatforms,
  );
  for (final brightness in Brightness.values) {
    testWidgets(
      'metadata capsule hover paints and clears in $brightness',
      (tester) async {
        final capture = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: 320,
                  child: WorkDetailMetadata(
                    voiceActors: const ['Voice'],
                    tags: const ['Tag'],
                    onCopy: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        addTearDown(mouse.removePointer);
        for (final name in ['voice_actor_Voice', 'tag_#Tag']) {
          final capsule = find.byKey(ValueKey('work_detail_$name'));
          final rect = tester.getRect(capsule);
          final point = Offset(rect.center.dx, rect.top + 3);
          final before = await _pixel(tester, capture, point);
          await mouse.moveTo(rect.center);
          await tester.pumpAndSettle();
          expect(
            await _pixel(tester, capture, point),
            isNot(before),
            reason: name,
          );
          await mouse.moveTo(const Offset(500, 500));
          await tester.pumpAndSettle();
          expect(await _pixel(tester, capture, point), before, reason: name);
        }
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'work card element press paints within its own bounds in $brightness',
      (tester) async {
        final capture = GlobalKey();
        const element = ValueKey('work-card-element');
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: capture,
                child: const Material(
                  child: Center(
                    child: ElementActionMenu.workCard(
                      'Tag',
                      SizedBox(
                        key: element,
                        width: 80,
                        height: 24,
                        child: Center(child: Text('#Tag')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final rect = tester.getRect(find.byKey(element));
        final inside = rect.centerLeft + const Offset(8, 0);
        final outside = rect.centerLeft - const Offset(8, 0);
        final isWindows = defaultTargetPlatform == TargetPlatform.windows;
        final pointer = await tester.createGesture(
          kind: isWindows ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
        );
        await pointer.addPointer(location: outside);
        addTearDown(pointer.removePointer);
        await tester.pumpAndSettle();
        final before = await _pixel(tester, capture, inside);
        final outsideBefore = await _pixel(tester, capture, outside);

        if (isWindows) {
          await pointer.moveTo(inside);
          await tester.pumpAndSettle();
          expect(await _pixel(tester, capture, inside), isNot(before));
        }
        final beforePress = await _pixel(tester, capture, inside);
        await pointer.down(inside);
        await tester.pump(const Duration(milliseconds: 200));
        expect(await _pixel(tester, capture, inside), isNot(beforePress));
        expect(await _pixel(tester, capture, outside), outsideBefore);

        await pointer.cancel();
        await tester.pumpAndSettle();
        expect(await _pixel(tester, capture, inside), beforePress);
        if (isWindows) {
          await pointer.moveTo(outside);
          await tester.pumpAndSettle();
        }
        expect(await _pixel(tester, capture, inside), before);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'metadata stays still until manually scrolled on both platforms',
    (tester) async {
      Future<void> pumpMetadata({required bool overflowing}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: WorkDetailMetadata(
                  key: ValueKey(overflowing),
                  voiceActors: overflowing
                      ? List.generate(12, (index) => 'Voice actor $index')
                      : const ['Voice'],
                  tags: overflowing
                      ? List.generate(12, (index) => 'Work tag $index')
                      : const ['ASMR'],
                  onCopy: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      ScrollPosition position(String prefix) => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(ValueKey('work_detail_${prefix}_scroller')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      await pumpMetadata(overflowing: true);
      for (final prefix in ['voice_actor', 'tag']) {
        expect(position(prefix).maxScrollExtent, greaterThan(0));
        expect(position(prefix).pixels, 0);
      }
      await pumpMetadata(overflowing: false);
      for (final prefix in ['voice_actor', 'tag']) {
        expect(position(prefix).maxScrollExtent, 0);
        expect(position(prefix).pixels, 0);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    },
    variant: kBothPlatforms,
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'metadata builds visible capsules and keeps all items reachable at scale $scale',
      (tester) async {
        final copied = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: tester.view.physicalSize / tester.view.devicePixelRatio,
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: SizedBox(
                  width: 320,
                  child: WorkDetailMetadata(
                    voiceActors: List.generate(60, (i) => 'Voice actor $i'),
                    tags: List.generate(60, (i) => 'Long work tag $i'),
                    onCopy: copied.add,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Voice actor 0'), findsOneWidget);
        expect(find.text('#Long work tag 0'), findsOneWidget);
        expect(find.text('Voice actor 59'), findsNothing);
        expect(find.text('#Long work tag 59'), findsNothing);
        expect(find.byType(InkWell).evaluate().length, lessThan(30));
        for (final prefix in ['voice_actor', 'tag']) {
          final fade = find.byKey(ValueKey('work_detail_${prefix}_edge_fade'));
          expect(tester.widget(fade), isA<HorizontalEdgeFadeScroll>());
          expect(
            find.descendant(
              of: fade,
              matching: find.byWidgetPredicate(
                (widget) => widget is ShaderMask,
              ),
            ),
            findsOneWidget,
          );
          final list = find.byKey(ValueKey('work_detail_${prefix}_scroller'));
          final scrollable = find.descendant(
            of: list,
            matching: find.byType(Scrollable),
          );
          final state = tester.state<ScrollableState>(scrollable);
          if (defaultTargetPlatform == TargetPlatform.windows) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: tester.getCenter(list),
                scrollDelta: const Offset(0, 100),
              ),
            );
            await tester.pump();
            expect(state.position.pixels, greaterThan(0));
          }
          final last = find.text(
            prefix == 'tag' ? '#Long work tag 59' : 'Voice actor 59',
          );
          await tester.scrollUntilVisible(
            last,
            600,
            scrollable: scrollable,
            maxScrolls: 200,
          );
          await tester.ensureVisible(last);
          await tester.pumpAndSettle();
          // A long label can be wider than the viewport at large text scales.
          final position = tester
              .getRect(last)
              .intersect(tester.getRect(list))
              .center;
          if (defaultTargetPlatform == TargetPlatform.windows) {
            await tester.tapAt(
              position,
              buttons: kSecondaryMouseButton,
              kind: PointerDeviceKind.mouse,
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Copy').hitTestable());
          } else {
            await tester.tapAt(position);
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        expect(copied, ['Voice actor 59', 'Long work tag 59']);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'Metadata copies on tap and opens the platform action menu',
    (tester) async {
      final copied = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkDetailMetadata(
              voiceActors: const ['Voice'],
              tags: const ['#Tag'],
              onCopy: copied.add,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Voice'));
      expect(copied, ['Voice']);
      await tester.tap(find.text('#Tag'));
      expect(copied, ['Voice', 'Tag']);
      expect(
        tester
                .getRect(find.byKey(const ValueKey('work_detail_voice_actor_Voice')))
                .left -
            tester.getRect(find.byIcon(Icons.record_voice_over_rounded)).right,
        closeTo(8, 0.01),
      );
      expect(
        tester
                .getRect(find.byKey(const ValueKey('work_detail_tag_#Tag')))
                .left -
            tester.getRect(find.byIcon(Icons.local_offer_rounded)).right,
        closeTo(8, 0.01),
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('work_detail_tag_#Tag')),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.button == true &&
                widget.properties.label == '#Tag',
          ),
        ),
        findsOneWidget,
      );

      if (defaultTargetPlatform == TargetPlatform.windows) {
        await tester.tap(
          find.text('#Tag'),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
      } else {
        await tester.longPress(find.text('#Tag'));
      }
      await tester.pumpAndSettle();

      expect(copied, ['Voice', 'Tag']);
      expect(find.text('Search online'), findsOneWidget);
      expect(find.text('Search locally'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied, ['Voice', 'Tag', 'Tag']);
    },
    variant: kBothPlatforms,
  );
}
