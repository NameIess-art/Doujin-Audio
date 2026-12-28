import 'package:doujin_audio/core/widgets/sliver_masonry_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('packs variable-height items into shortest column without gaps', (
    tester,
  ) async {
    const heights = <double>[120, 220, 100, 140, 90, 160];
    const spacing = 8.0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 408,
            height: 800,
            child: CustomScrollView(
              slivers: [
                SliverMasonryGrid.builder(
                  crossAxisCount: 2,
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                  itemCount: heights.length,
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey<int>(index),
                    height: heights[index],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final rect0 = tester.getRect(find.byKey(const ValueKey<int>(0)));
    final rect1 = tester.getRect(find.byKey(const ValueKey<int>(1)));
    final rect2 = tester.getRect(find.byKey(const ValueKey<int>(2)));
    final rect3 = tester.getRect(find.byKey(const ValueKey<int>(3)));
    final rect4 = tester.getRect(find.byKey(const ValueKey<int>(4)));

    // Item 0 (col 0, h=120), Item 1 (col 1, h=220)
    expect(rect0.left, 0);
    expect(rect0.top, 0);
    expect(rect0.width, 200);
    expect(rect1.left, 208);
    expect(rect1.top, 0);
    expect(rect1.width, 200);

    // Item 2 goes into col 0 directly below item 0 with exact spacing (no gap).
    expect(rect2.left, 0);
    expect(rect2.top, 120 + spacing);
    // Col 0 is now at 120 + 8 + 100 = 228; col 1 is at 220, so item 3 goes to col 1.
    expect(rect3.left, 208);
    expect(rect3.top, 220 + spacing);
    // Col 0 (228) < Col 1 (368), so item 4 goes to col 0 directly below item 2.
    expect(rect4.left, 0);
    expect(rect4.top, 120 + spacing + 100 + spacing);
  });

  testWidgets('reflows seamlessly when a mounted item changes height', (
    tester,
  ) async {
    final expanded = ValueNotifier<bool>(false);
    addTearDown(expanded.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 408,
            height: 800,
            child: ValueListenableBuilder<bool>(
              valueListenable: expanded,
              builder: (context, isExpanded, _) => CustomScrollView(
                slivers: [
                  SliverMasonryGrid.builder(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    itemCount: 4,
                    itemBuilder: (context, index) => SizedBox(
                      key: ValueKey<int>(index),
                      height: index == 0 ? (isExpanded ? 260 : 100) : 120,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // Initially item 0 (h=100) is shorter than item 1 (h=120), so item 2 is in col 0.
    expect(tester.getRect(find.byKey(const ValueKey<int>(2))).left, 0);
    expect(tester.getRect(find.byKey(const ValueKey<int>(2))).top, 108);

    // Expand item 0 to 260: now col 1 (120) is shorter than col 0 (260), so
    // item 2 moves cleanly to col 1 at y=128 without gap or overlap.
    expanded.value = true;
    await tester.pump();

    final rect0 = tester.getRect(find.byKey(const ValueKey<int>(0)));
    final rect2 = tester.getRect(find.byKey(const ValueKey<int>(2)));
    final rect3 = tester.getRect(find.byKey(const ValueKey<int>(3)));
    expect(rect0.height, 260);
    expect(rect2.left, 208);
    expect(rect2.top, 128);
    expect(rect3.left, 208);
    expect(rect3.top, 256);
  });

  testWidgets('scrolls down, scrolls back up, and jumps to top cleanly', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 408,
            height: 500,
            child: CustomScrollView(
              controller: controller,
              slivers: [
                SliverMasonryGrid.builder(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  itemCount: 80,
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey<int>(index),
                    height: 90 + (index % 5) * 35,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final initialRect0 = tester.getRect(find.byKey(const ValueKey<int>(0)));

    // Scroll down in steps so offscreen leading items are garbage collected.
    for (var offset = 400.0; offset <= 2400.0; offset += 400.0) {
      controller.jumpTo(offset);
      await tester.pump();
    }
    expect(find.byKey(const ValueKey<int>(0)), findsNothing);

    // Scroll back up to intermediate offset and then jump all the way to top.
    controller.jumpTo(1200);
    await tester.pump();
    controller.jumpTo(0);
    await tester.pump();

    expect(find.byKey(const ValueKey<int>(0)), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey<int>(0))), initialRect0);
  });

  testWidgets('zero-height item does not add double vertical spacing', (
    tester,
  ) async {
    const heights = <double>[100, 140, 0, 80];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 408,
            height: 600,
            child: CustomScrollView(
              slivers: [
                SliverMasonryGrid.builder(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 8,
                  itemCount: heights.length,
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey<int>(index),
                    height: heights[index],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final rect0 = tester.getRect(find.byKey(const ValueKey<int>(0)));
    final rect3 = tester.getRect(find.byKey(const ValueKey<int>(3)));
    expect(rect3.left, rect0.left);
    expect(rect3.top, rect0.bottom + 10);
  });

  testWidgets(
    'cached jumps build only the destination viewport in both directions',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final built = <int>[];
      final placements = <({int column, double offset})>[];
      final ends = [0.0, 0.0];
      double heightAt(int index) => index % 17 == 0 ? 0 : 90 + (index % 5) * 35;
      for (var index = 0; index < 600; index++) {
        final column = ends[0] <= ends[1] ? 0 : 1;
        final height = heightAt(index);
        final offset = height == 0 || ends[column] == 0
            ? ends[column]
            : ends[column] + 8;
        placements.add((column: column, offset: offset));
        if (height > 0) ends[column] = offset + height;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              controller: controller,
              cacheExtent: 0,
              slivers: [
                SliverMasonryGrid.builder(
                  crossAxisCount: 2,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  itemCount: placements.length,
                  itemBuilder: (context, index) {
                    built.add(index);
                    return SizedBox(
                      key: ValueKey<int>(index),
                      height: heightAt(index),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
      // Measure the region once, then jump between already measured middle pages.
      for (var offset = 1000.0; offset <= 42000; offset += 1000) {
        controller.jumpTo(offset);
        await tester.pump();
      }
      for (final offset in [3000.0, 24000.0, 9000.0, 36000.0]) {
        built.clear();
        controller.jumpTo(offset);
        await tester.pump();
        expect(
          built.length,
          lessThan(30),
          reason: 'Jump to $offset rebuilt ${built.length} items',
        );
        expect(built, isNotEmpty);
        final itemWidth =
            (tester.getSize(find.byType(CustomScrollView)).width - 8) / 2;
        for (final index in built) {
          final finder = find.byKey(ValueKey<int>(index));
          if (finder.evaluate().isEmpty) continue;
          final rect = tester.getRect(finder);
          expect(rect.top, closeTo(placements[index].offset - offset, 0.01));
          expect(
            rect.left,
            closeTo(placements[index].column * (itemWidth + 8), 0.01),
          );
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('layout key invalidation remeasures offscreen heights', (
    tester,
  ) async {
    final controller = ScrollController();
    final revision = ValueNotifier<int>(0);
    addTearDown(controller.dispose);
    addTearDown(revision.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: revision,
            builder: (context, value, _) => CustomScrollView(
              controller: controller,
              cacheExtent: 0,
              slivers: [
                SliverMasonryGrid.builder(
                  crossAxisCount: 2,
                  layoutKey: value,
                  itemCount: 120,
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey<int>(index),
                    height: index == 0 && value > 0 ? 200 : 100,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    controller.jumpTo(2400);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey<int>(48))), Offset.zero);
    expect(find.byKey(const ValueKey<int>(0)), findsNothing);
    revision.value++;
    await tester.pump();
    expect(
      tester.getTopLeft(find.byKey(const ValueKey<int>(48))),
      Offset(tester.getSize(find.byType(CustomScrollView)).width / 2, 0),
    );
    expect(tester.getTopLeft(find.byKey(const ValueKey<int>(47))), Offset.zero);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cold grid jumps and invalidation only build local cards', (
    tester,
  ) async {
    final controller = ScrollController();
    final gridKey = GlobalKey();
    final revision = ValueNotifier<int>(0);
    addTearDown(controller.dispose);
    addTearDown(revision.dispose);
    final built = <int>[];
    const destination = 42000.0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder<int>(
          valueListenable: revision,
          builder: (_, value, _) => CustomScrollView(
            controller: controller,
            slivers: [
              SliverMasonryGrid.builder(
                key: gridKey,
                crossAxisCount: 3,
                layoutKey: value,
                estimatedItemExtent: 200,
                itemCount: 10000,
                itemBuilder: (_, index) {
                  built.add(index);
                  return SizedBox(
                    key: ValueKey(index),
                    height: 140.0 + (index % 5) * 30,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    final render =
        gridKey.currentContext!.findRenderObject()! as RenderSliverMasonryGrid;
    for (final offset in [destination, 3000.0, destination]) {
      built.clear();
      controller.jumpTo(offset);
      await tester.pump();
      expect(controller.offset, offset);
      expect(built.length, inInclusiveRange(1, 35));
      final visible = render.visibleItemRange!;
      expect(visible.last, greaterThan(visible.first));
      final firstCard = find.byKey(ValueKey(visible.first));
      final top = render.scrollOffsetForIndex(visible.first)! - offset;
      expect(tester.getTopLeft(firstCard).dy, closeTo(top, 0.01));
      expect(tester.getBottomLeft(firstCard).dy, greaterThan(0));
    }
    built.clear();
    revision.value++;
    await tester.pump();
    expect(controller.offset, destination);
    expect(built.length, inInclusiveRange(1, 45));
    expect(render.visibleItemRange!.first, greaterThan(500));
    expect(tester.takeException(), isNull);
  });

  testWidgets('deep grid stays anchored across same-column width changes', (
    tester,
  ) async {
    final controller = ScrollController();
    final width = ValueNotifier(600.0);
    addTearDown(controller.dispose);
    addTearDown(width.dispose);
    const targetRow = 100000;
    const spacing = 8.0;
    const destination = targetRow * (200.0 + spacing);
    var built = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: ValueListenableBuilder<double>(
            valueListenable: width,
            builder: (_, value, _) => SizedBox(
              width: value,
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  SliverMasonryGrid.builder(
                    crossAxisCount: 3,
                    mainAxisSpacing: spacing,
                    estimatedItemExtent: value / 3,
                    itemCount: 1000000,
                    itemBuilder: (_, index) {
                      built++;
                      return AspectRatio(
                        key: ValueKey(index),
                        aspectRatio: 1,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final first = find.byKey(const ValueKey(targetRow * 3));
    built = 0;
    controller.jumpTo(destination);
    await tester.pump();
    expect(tester.getTopLeft(first), Offset.zero);
    expect(built, lessThan(40));
    final jumpBuilds = built;
    built = 0;
    width.value = 603;
    await tester.pump();
    expect(controller.offset, destination);
    expect(tester.getSize(first), const Size(201, 201));
    expect(tester.getTopLeft(first).dy.abs(), lessThan(8));
    expect(built, lessThanOrEqualTo(jumpBuilds + 3));
    controller.jumpTo(0);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey(0))), Offset.zero);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scrolling from bottom to top after a cold jump keeps visible cards in their columns without gaps or overlaps',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      const cols = 3;
      const spacing = 8.0;
      const itemCount = 150;
      double heightAt(int index) => 110.0 + ((index * 37) % 7) * 28.0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 616,
              height: 600,
              child: CustomScrollView(
                controller: controller,
                cacheExtent: 200,
                slivers: [
                  SliverMasonryGrid.builder(
                    crossAxisCount: cols,
                    mainAxisSpacing: spacing,
                    crossAxisSpacing: spacing,
                    estimatedItemExtent: 200,
                    itemCount: itemCount,
                    itemBuilder: (_, index) => SizedBox(
                      key: ValueKey<int>(index),
                      height: heightAt(index),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Cold jump straight to the bottom (simulating scrollbar drag or fast jump).
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();

      Map<int, Rect> visibleRects() {
        final result = <int, Rect>{};
        for (var i = 0; i < itemCount; i++) {
          final finder = find.byKey(ValueKey<int>(i));
          if (finder.evaluate().isEmpty) continue;
          final rect = tester.getRect(finder);
          if (rect.bottom > 0 && rect.top < 600) {
            result[i] = rect;
          }
        }
        return result;
      }

      void expectNoColumnOverlapOrGap(Map<int, Rect> rects) {
        final byColumn = <int, List<Rect>>{};
        for (final rect in rects.values) {
          final col = (rect.left / 208).round();
          byColumn.putIfAbsent(col, () => <Rect>[]).add(rect);
        }
        for (final columnRects in byColumn.values) {
          columnRects.sort((a, b) => a.top.compareTo(b.top));
          for (var i = 1; i < columnRects.length; i++) {
            expect(
              columnRects[i].top - columnRects[i - 1].bottom,
              closeTo(spacing, 0.5),
            );
          }
        }
      }

      var previous = visibleRects();
      expect(previous, isNotEmpty);
      expectNoColumnOverlapOrGap(previous);

      // Scroll smoothly from bottom to top all the way to 0.
      var steps = 0;
      while (controller.offset > 0 && steps < 200) {
        steps++;
        final next = (controller.offset - 120).clamp(0.0, double.infinity);
        controller.jumpTo(next);
        await tester.pump();
        final current = visibleRects();
        expect(current, isNotEmpty);
        expectNoColumnOverlapOrGap(current);
        for (final entry in previous.entries) {
          final now = current[entry.key];
          if (now == null) continue;
          expect(
            now.left,
            closeTo(entry.value.left, 0.01),
            reason:
                'Card ${entry.key} swapped columns while scrolling up at step $steps (offset=${controller.offset})',
          );
        }
        previous = current;
      }

      expect(controller.offset, 0);
      final atTop = visibleRects();
      final byCol = <int, double>{};
      for (final rect in atTop.values) {
        final col = (rect.left / 208).round();
        final prevMin = byCol[col];
        if (prevMin == null || rect.top < prevMin) byCol[col] = rect.top;
      }
      expect(byCol.length, cols);
      for (final top in byCol.values) {
        expect(top, closeTo(0.0, 0.01));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'scrolling from bottom to top after same-column width change keeps visible cards in their columns',
    (tester) async {
      final controller = ScrollController();
      final width = ValueNotifier<double>(616);
      addTearDown(controller.dispose);
      addTearDown(width.dispose);
      const cols = 3;
      const spacing = 8.0;
      const itemCount = 90;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: ValueListenableBuilder<double>(
                valueListenable: width,
                builder: (_, currentWidth, _) => SizedBox(
                  width: currentWidth,
                  height: 600,
                  child: CustomScrollView(
                    controller: controller,
                    cacheExtent: 150,
                    slivers: [
                      SliverMasonryGrid.builder(
                        crossAxisCount: cols,
                        mainAxisSpacing: spacing,
                        crossAxisSpacing: spacing,
                        estimatedItemExtent: 200,
                        itemCount: itemCount,
                        itemBuilder: (_, index) => AspectRatio(
                          key: ValueKey<int>(index),
                          aspectRatio: 0.75 + (index % 4) * 0.2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Scroll down sequentially so all items are measured at the initial width.
      for (var i = 0; i < 40; i++) {
        final next = (controller.offset + 250).clamp(
          0.0,
          controller.position.maxScrollExtent,
        );
        controller.jumpTo(next);
        await tester.pump();
        if (next >= controller.position.maxScrollExtent) break;
      }

      // Change width within the same column count (e.g. toggling sidebar).
      width.value = 676;
      await tester.pump();

      Map<int, double> visibleLefts() {
        final result = <int, double>{};
        for (var i = 0; i < itemCount; i++) {
          final finder = find.byKey(ValueKey<int>(i));
          if (finder.evaluate().isEmpty) continue;
          final rect = tester.getRect(finder);
          if (rect.bottom > 0 && rect.top < 600) {
            result[i] = rect.left;
          }
        }
        return result;
      }

      var previous = visibleLefts();
      expect(previous, isNotEmpty);

      // Scroll back up to top: cards must not swap columns on upward scroll.
      var steps = 0;
      while (controller.offset > 0 && steps < 120) {
        steps++;
        controller.jumpTo((controller.offset - 120).clamp(0.0, double.infinity));
        await tester.pump();
        final current = visibleLefts();
        for (final entry in previous.entries) {
          final now = current[entry.key];
          if (now == null) continue;
          expect(
            now,
            closeTo(entry.value, 0.01),
            reason:
                'Card ${entry.key} swapped columns after width change at step $steps',
          );
        }
        previous = current;
      }
      expect(controller.offset, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep reversals preserve measured positions and visible anchors',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: CustomScrollView(
            controller: controller,
            cacheExtent: 120,
            slivers: [
              SliverMasonryGrid.builder(
                crossAxisCount: 3,
                mainAxisSpacing: 8,
                estimatedItemExtent: 150,
                itemCount: 50000,
                itemBuilder: (_, i) => SizedBox(
                  key: ValueKey<int>(i),
                  height: 65 + (i * 71 % 210).toDouble(),
                ),
              ),
            ],
          ),
        ),
      );
      controller.jumpTo(800000);
      await tester.pump();
      final grid = tester.renderObject<RenderSliverMasonryGrid>(
        find.byType(SliverMasonryGrid),
      );
      final origin = controller.offset;
      final anchor = grid.visibleItemRange!.last;
      final original = grid.scrollOffsetForIndex(anchor)!;
      for (var cycle = 0; cycle < 3; cycle++) {
        for (final direction in [-1, 1]) {
          for (var step = 0; step < 40; step++) {
            final range = grid.visibleItemRange!;
            final index = (range.first + range.last) ~/ 2;
            final before = grid.scrollOffsetForIndex(index)!;
            controller.jumpTo(controller.offset + 155 * direction);
            await tester.pump();
            expect(grid.scrollOffsetForIndex(index), closeTo(before, 0.01));
            expect(grid.scrollOffsetForIndex(anchor), closeTo(original, 0.01));
          }
        }
        expect(controller.offset, closeTo(origin, 0.01));
        expect(find.byKey(ValueKey<int>(anchor)), findsOneWidget);
      }
    },
  );

  testWidgets(
    'scrolling back down after upward-anchored scroll keeps all columns filled without gaps',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      const cols = 3;
      const spacing = 8.0;
      const itemCount = 120;
      // Highly varied heights provoke non-monotonic offsets when packing upward.
      double heightAt(int i) => const [60.0, 310.0, 95.0, 270.0, 75.0][i % 5];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 616,
                height: 600,
                child: CustomScrollView(
                  controller: controller,
                  cacheExtent: 120,
                  slivers: [
                    SliverMasonryGrid.builder(
                      crossAxisCount: cols,
                      mainAxisSpacing: spacing,
                      crossAxisSpacing: spacing,
                      estimatedItemExtent: 180,
                      itemCount: itemCount,
                      itemBuilder: (_, index) => SizedBox(
                        key: ValueKey<int>(index),
                        height: heightAt(index),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();

      Map<int, Rect> visibleRects() {
        final result = <int, Rect>{};
        for (var i = 0; i < itemCount; i++) {
          final finder = find.byKey(ValueKey<int>(i));
          if (finder.evaluate().isEmpty) continue;
          final rect = tester.getRect(finder);
          if (rect.bottom > 0 && rect.top < 600) result[i] = rect;
        }
        return result;
      }

      void expectEveryColumnCovered(Map<int, Rect> rects) {
        final byCol = <int, List<Rect>>{};
        for (final rect in rects.values) {
          final col = (rect.left / 208).round();
          byCol.putIfAbsent(col, () => <Rect>[]).add(rect);
        }
        expect(byCol.length, cols);
        for (final columnRects in byCol.values) {
          columnRects.sort((a, b) => a.top.compareTo(b.top));
          expect(columnRects.first.top, lessThanOrEqualTo(spacing + 0.5));
          for (var i = 1; i < columnRects.length; i++) {
            expect(
              columnRects[i].top - columnRects[i - 1].bottom,
              closeTo(spacing, 0.5),
            );
          }
          expect(columnRects.last.bottom, greaterThanOrEqualTo(600 - spacing));
        }
      }

      // Scroll up partway, then reverse and scroll back down through the
      // upward-anchored placements.
      for (var step = 0; step < 25 && controller.offset > 0; step++) {
        controller.jumpTo((controller.offset - 130).clamp(0.0, double.infinity));
        await tester.pump();
      }
      var previous = visibleRects();
      expectEveryColumnCovered(previous);

      for (var step = 0; step < 20; step++) {
        final next = (controller.offset + 130).clamp(
          0.0,
          controller.position.maxScrollExtent,
        );
        if ((next - controller.offset).abs() < 1) break;
        controller.jumpTo(next);
        await tester.pump();
        final current = visibleRects();
        if (controller.offset < controller.position.maxScrollExtent - 50) {
          expectEveryColumnCovered(current);
        }
        for (final entry in previous.entries) {
          final now = current[entry.key];
          if (now == null) continue;
          expect(now.left, closeTo(entry.value.left, 0.01));
        }
        previous = current;
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'scrolling upward when an offscreen card changed height keeps visible cards stable',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      const cols = 3;
      const spacing = 8.0;
      const itemCount = 60;
      var expandOffscreen = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 616,
                height: 600,
                child: CustomScrollView(
                  controller: controller,
                  cacheExtent: 120,
                  slivers: [
                    SliverMasonryGrid.builder(
                      crossAxisCount: cols,
                      mainAxisSpacing: spacing,
                      crossAxisSpacing: spacing,
                      estimatedItemExtent: 180,
                      itemCount: itemCount,
                      itemBuilder: (_, index) {
                        final base = 130.0 + (index % 4) * 35.0;
                        final extra = expandOffscreen && index < 30 ? 48.0 : 0.0;
                        return SizedBox(
                          key: ValueKey<int>(index),
                          height: base + extra,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Scroll sequentially to the bottom so all heights are measured.
      for (var i = 0; i < 40; i++) {
        final next = (controller.offset + 220).clamp(
          0.0,
          controller.position.maxScrollExtent,
        );
        controller.jumpTo(next);
        await tester.pump();
        if (next >= controller.position.maxScrollExtent) break;
      }

      // Offscreen cards above the viewport finish loading taller content.
      expandOffscreen = true;

      Map<int, double> visibleLefts() {
        final result = <int, double>{};
        for (var i = 0; i < itemCount; i++) {
          final finder = find.byKey(ValueKey<int>(i));
          if (finder.evaluate().isEmpty) continue;
          final rect = tester.getRect(finder);
          if (rect.bottom > 0 && rect.top < 600) result[i] = rect.left;
        }
        return result;
      }

      var previous = visibleLefts();
      expect(previous, isNotEmpty);

      for (var step = 0; step < 60 && controller.offset > 0; step++) {
        controller.jumpTo((controller.offset - 120).clamp(0.0, double.infinity));
        await tester.pump();
        final current = visibleLefts();
        for (final entry in previous.entries) {
          final now = current[entry.key];
          if (now == null) continue;
          expect(
            now,
            closeTo(entry.value, 0.01),
            reason: 'Card ${entry.key} swapped columns at upward step $step',
          );
        }
        previous = current;
      }
      expect(controller.offset, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
