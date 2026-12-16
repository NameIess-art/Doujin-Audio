import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/widgets/windows_horizontal_wheel_scroll.dart';
import 'package:doujin_audio/core/widgets/windows_smooth_scroll_controller.dart';

void main() {
  testWidgets('Windows horizontal wheel respects disabled scrolling', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final horizontal = WindowsSmoothScrollController();
    addTearDown(horizontal.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 150,
          height: 48,
          child: WindowsHorizontalWheelScroll(
            controller: horizontal,
            builder: (controller) => ListView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              children: const [SizedBox(width: 1600)],
            ),
          ),
        ),
      ),
    );

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(WindowsHorizontalWheelScroll)),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await tester.pumpAndSettle();
    expect(horizontal.offset, 0);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows wheel stays inside a horizontal strip at its edge', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final horizontal = WindowsSmoothScrollController();
    final vertical = WindowsSmoothScrollController();
    addTearDown(horizontal.dispose);
    addTearDown(vertical.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: vertical,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  key: const ValueKey('horizontal_region'),
                  width: 150,
                  height: 48,
                  child: WindowsHorizontalWheelScroll(
                    controller: horizontal,
                    builder: (controller) => ListView(
                      controller: controller,
                      scrollDirection: Axis.horizontal,
                      children: List.generate(
                        8,
                        (index) => SizedBox(width: 100, child: Text('$index')),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 48,
                child: WindowsHorizontalWheelScroll(
                  builder: (controller) => ListView(
                    key: const ValueKey('short_horizontal_region'),
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    children: const [SizedBox(width: 100)],
                  ),
                ),
              ),
              const SizedBox(height: 1500),
            ],
          ),
        ),
      ),
    );

    final position = tester.getCenter(
      find.byKey(const ValueKey('horizontal_region')),
    );
    await tester.sendEventToBinding(
      PointerScrollEvent(position: position, scrollDelta: const Offset(0, 120)),
    );
    await tester.pumpAndSettle();
    expect(horizontal.offset, greaterThan(0));
    expect(vertical.offset, 0);

    horizontal.jumpTo(0);
    for (final delta in [80.0, -80.0]) {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: position, scrollDelta: Offset(0, delta)),
      );
    }
    await tester.pumpAndSettle();
    expect(horizontal.offset, 0);
    expect(vertical.offset, 0);

    horizontal.jumpTo(horizontal.position.maxScrollExtent);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: position, scrollDelta: const Offset(0, 120)),
    );
    await tester.pump();
    expect(horizontal.offset, horizontal.position.maxScrollExtent);
    expect(vertical.offset, 0);

    // Non-overflowing horizontal strips let vertical wheel events pass through.
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(
          find.byKey(const ValueKey('short_horizontal_region')),
        ),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await tester.pumpAndSettle();
    expect(vertical.offset, greaterThan(0));
    vertical.jumpTo(0);
    await tester.pump();

    // Native horizontal wheel delta (dx) scrolls the horizontal strip directly.
    horizontal.jumpTo(0);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: position, scrollDelta: const Offset(90, 0)),
    );
    await tester.pumpAndSettle();
    expect(horizontal.offset, 90);
    expect(vertical.offset, 0);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: position + const Offset(0, 120),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await tester.pump();
    expect(vertical.offset, inExclusiveRange(0, 120));

    // A wheel animation on the outer list must leave the inner region hit-testable.
    horizontal.jumpTo(0);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: position, scrollDelta: const Offset(0, 80)),
    );
    await tester.pumpAndSettle();
    expect(horizontal.offset, 80);
    expect(vertical.offset, 120);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Android wheel leaves the horizontal strip unchanged', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final horizontal = ScrollController();
    addTearDown(horizontal.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 150,
          height: 48,
          child: WindowsHorizontalWheelScroll(
            controller: horizontal,
            builder: (controller) => ListView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              children: List.generate(
                8,
                (index) => SizedBox(width: 100, child: Text('$index')),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(WindowsHorizontalWheelScroll)),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await tester.pump();
    expect(horizontal.offset, 0);
    debugDefaultTargetPlatformOverride = null;
  });
}
