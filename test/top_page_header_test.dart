import 'support/test_helpers.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart' show appHoverTint;
import 'package:doujin_audio/core/widgets/app_tap_highlight.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/app_edge_fade_mask.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _HeaderLayoutProbe extends SingleChildLayoutDelegate {
  int layouts = 0;

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    layouts++;
    return Offset.zero;
  }

  @override
  bool shouldRelayout(_HeaderLayoutProbe oldDelegate) => false;
}

void main() {
  testWidgets('inactive categories only tint their text', (tester) async {
    String? tapped;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: defaultTargetPlatform),
        home: Scaffold(
          body: SegmentedCategoryPillStrip<String>(
            items: const ['Latest', 'History'],
            selected: 'Latest',
            onSelected: (item) => tapped = item,
            labelBuilder: (item) => item,
            itemKeyBuilder: (item) => ValueKey(item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('History'));
    final ink = tester.widget<InkWell>(target);
    expect(
      ink.hoverColor,
      defaultTargetPlatform == TargetPlatform.windows
          ? appHoverTint(Theme.of(tester.element(target)).colorScheme)
          : Colors.transparent,
    );
    expect(ink.highlightColor, Colors.transparent);
    expect(ink.splashFactory, NoSplash.splashFactory);
    Color? textColor() => tester.widget<RichText>(
      find.descendant(of: target, matching: find.byType(RichText)),
    ).text.style?.color;
    final idle = textColor();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(target));
    await tester.pumpAndSettle();
    expect(textColor(), isNot(idle));
    await mouse.down(tester.getCenter(target));
    await tester.pumpAndSettle();
    expect(textColor(), isNot(idle));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(tapped, 'History');
    expect(textColor(), idle);
  }, variant: kBothPlatforms);

  testWidgets('equal-height header fades skip parent layout on ticks', (
    tester,
  ) async {
    final probe = _HeaderLayoutProbe();
    final selected = ValueNotifier(false);
    addTearDown(selected.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: CustomSingleChildLayout(
          delegate: probe,
          child: ValueListenableBuilder<bool>(
            valueListenable: selected,
            builder: (_, value, _) => AppHeaderTransition(
              child: SizedBox(key: ValueKey(value), height: 56, width: 300),
            ),
          ),
        ),
      ),
    );
    selected.value = true;
    await tester.pump();
    final initialLayouts = probe.layouts;
    expect(initialLayouts, greaterThan(0));
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(probe.layouts, initialLayouts);
    await tester.pumpAndSettle();
  });

  testWidgets('header glass keeps its blur sigma while scrolling fast', (
    tester,
  ) async {
    for (final barStyle in AppBarStyle.values) {
      late BuildContext listContext;
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey<AppBarStyle>(barStyle),
          theme: ThemeData(
            extensions: [
              AppDesignTokens.light.copyWith(
                barGlassEnabled: true,
                headerBarStyle: barStyle,
              ),
            ],
          ),
          home: Scaffold(
            body: ScrollActivityGate(
              child: Stack(
                children: [
                  Builder(
                    builder: (context) {
                      listContext = context;
                      return const SizedBox.expand();
                    },
                  ),
                  const TopPageHeader(title: 'Library'),
                ],
              ),
            ),
          ),
        ),
      );
      final glass = find.byType(AppGlassSurface);
      final backdrop = find.byType(BackdropFilter);
      final renderFilter = tester.renderObject<RenderBackdropFilter>(backdrop);
      final originalFilter = renderFilter.filterConfig;
      FixedScrollMetrics metrics(double pixels) => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 5000,
        pixels: pixels,
        viewportDimension: 600,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );

      ScrollStartNotification(
        metrics: metrics(0),
        context: listContext,
      ).dispatch(listContext);
      await tester.pump(const Duration(milliseconds: 16));
      ScrollUpdateNotification(
        metrics: metrics(80),
        context: listContext,
        scrollDelta: 80,
      ).dispatch(listContext);
      await tester.pump();
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(listContext),
        isTrue,
      );
      expect(
        tester.widget<AppGlassSurface>(glass).blurSigma,
        AppGlassSurface.defaultBlurSigma,
      );
      expect(
        tester.renderObject<RenderBackdropFilter>(backdrop),
        same(renderFilter),
      );
      expect(renderFilter.enabled, isTrue);
      expect(renderFilter.filterConfig, originalFilter);

      ScrollEndNotification(
        metrics: metrics(80),
        context: listContext,
      ).dispatch(listContext);
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        tester.widget<AppGlassSurface>(glass).blurSigma,
        AppGlassSurface.defaultBlurSigma,
      );
      expect(renderFilter.filterConfig, originalFilter);
      expect(
        tester.renderObject<RenderBackdropFilter>(backdrop),
        same(renderFilter),
      );
    }
  }, variant: kBothPlatforms);

  testWidgets('long header title and count share the available width', (
    tester,
  ) async {
    const title = 'オンライン音声ライブラリ';
    const count = '123456作品';
    for (final width in [320.0, 550.0, 240.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: width,
              child: const HeaderTopCapsule(
                title: title,
                data: count,
                leading: Icon(Icons.cloud_outlined, size: 16),
              ),
            ),
          ),
        ),
      );
      final titleFinder = find.text(title);
      final countFinder = find.text(count);
      final capsule = tester.getRect(find.byType(HeaderTopCapsule));
      final titleBounds = tester.getRect(titleFinder);
      final countBounds = tester.getRect(countFinder);
      for (final finder in [titleFinder, countFinder]) {
        expect(
          tester.renderObject<RenderParagraph>(finder).didExceedMaxLines,
          isFalse,
          reason: 'Capsule width $width',
        );
        expect(tester.getRect(finder).width, greaterThan(0));
      }
      expect(titleBounds.right, lessThan(countBounds.left));
      expect(countBounds.right, closeTo(capsule.right - 14, 0.01));
      expect(
        tester.getSize(find.byIcon(Icons.cloud_outlined)),
        const Size(16, 16),
      );
      if (width == 550) {
        expect(titleBounds.width, tester.getSize(titleFinder).width);
        expect(countBounds.width, tester.getSize(countFinder).width);
      }
      expect(tester.takeException(), isNull);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'content capsules follow menu bar glass in $brightness',
      (tester) async {
        for (final enabled in [false, true, false]) {
          await tester.pumpWidget(
            MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: ThemeData(
                brightness: brightness,
                extensions: [
                  (brightness == Brightness.dark
                          ? AppDesignTokens.dark
                          : AppDesignTokens.light)
                      .copyWith(barGlassEnabled: enabled),
                ],
              ),
              home: const Scaffold(
                body: Column(
                  children: [
                    HeaderFloatingSurface(
                      followBarGlass: true,
                      child: Text('Viewer switcher'),
                    ),
                    HeaderFloatingButton(
                      followBarGlass: true,
                      child: Icon(Icons.fullscreen),
                    ),
                    HeaderFloatingSurface(child: Text('Other content')),
                  ],
                ),
              ),
            ),
          );
          expect(
            find.byType(BackdropFilter),
            enabled ? findsNWidgets(2) : findsNothing,
          );
          for (final filter in tester.widgetList<BackdropFilter>(
            find.byType(BackdropFilter),
          )) {
            expect(filter.blendMode, BlendMode.srcOver);
          }
          if (!enabled) {
            final decoration = tester.widget<DecoratedBox>(
              find.descendant(
                of: find.widgetWithText(HeaderFloatingSurface, 'Viewer switcher'),
                matching: find.byType(DecoratedBox),
              ),
            ).decoration as BoxDecoration;
            expect(decoration.color!.a, 1);
          }
          expect(
            tester.getSize(find.byType(HeaderFloatingButton)),
            const Size.square(AppPageHeaderMetrics.buttonSize),
          );
        }
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'page content stays eight pixels below single and multi row headers',
    (tester) async {
      for (final safeTop in [0.0, 24.0]) {
        for (final layout in ['title', 'capsule', 'two rows', 'search']) {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(padding: EdgeInsets.only(top: safeTop)),
                child: Scaffold(
                  body: Builder(
                    builder: (context) => Stack(
                      children: [
                        ListView(
                          padding: EdgeInsets.only(
                            top: AppPageHeaderMetrics.contentTopInset(
                              context,
                              additionalHeight:
                                  layout == 'two rows' || layout == 'search'
                                  ? 44
                                  : 0,
                            ),
                          ),
                          children: const [
                            SizedBox(
                              key: ValueKey('first-content'),
                              height: 50,
                            ),
                          ],
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: TopPageHeader(
                            title: layout == 'capsule' ? '' : 'Title',
                            topCapsuleTitle: layout == 'two rows'
                                ? 'Page'
                                : null,
                            titleWidget: layout == 'capsule'
                                ? const HeaderTopCapsule(title: 'Page')
                                : null,
                            additionalChild: layout == 'search'
                                ? const Padding(
                                    padding: EdgeInsets.fromLTRB(16, 6, 16, 0),
                                    child: HeaderFloatingSurface(
                                      child: Text('Search'),
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(find.byKey(const ValueKey('first-content'))).dy -
                tester.getBottomLeft(find.byType(TopPageHeader)).dy,
            8,
            reason: '$layout with safe top $safeTop',
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'unmasked header keeps Android fades independent of grouped backdrops',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
          ),
          home: const Scaffold(
            body: TopPageHeader(
              showFadeMask: false,
              titleWidget: SizedBox.shrink(),
              leading: HeaderFloatingButton(child: SizedBox.shrink()),
              trailing: HeaderFloatingButton(child: SizedBox.shrink()),
            ),
          ),
        ),
      );
      expect(find.byType(AppEdgeFadeMask), findsNothing);
      final filters = tester
          .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
          .toList();
      expect(filters, hasLength(2));
      if (Theme.of(tester.element(find.byType(TopPageHeader))).platform ==
          TargetPlatform.android) {
        expect(
          filters.map((filter) => filter.backdropKey),
          everyElement(isNull),
        );
      } else {
        expect(filters.first.backdropKey, isNotNull);
        expect(filters.last.backdropKey, same(filters.first.backdropKey));
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'header mask stretches immediately in both directions without fading',
    (tester) async {
      late StateSetter update;
      var tall = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (_, setState) {
              update = setState;
              return Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: AppHeaderTransition(
                      child: SizedBox(
                        key: ValueKey(tall),
                        height: tall ? 88 : 44,
                        child: const ColoredBox(color: Colors.blue),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      final mask = find.byType(AppEdgeFadeMask);
      final maskElement = tester.element(mask);
      expect(tester.getSize(mask).height, 44);
      update(() => tall = true);
      await tester.pump();
      expect(tester.getSize(mask).height, 44);
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.getSize(mask).height, inExclusiveRange(44, 88));
      await tester.pumpAndSettle();
      expect(tester.getSize(mask).height, 88);
      update(() => tall = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.getSize(mask).height, inExclusiveRange(44, 88));
      final reversingHeight = tester.getSize(mask).height;
      update(() => tall = true);
      await tester.pump();
      expect(tester.getSize(mask).height, closeTo(reversingHeight, 1e-6));
      await tester.pumpAndSettle();
      expect(tester.getSize(mask).height, 88);
      update(() => tall = false);
      await tester.pumpAndSettle();
      expect(tester.getSize(mask).height, 44);
      expect(tester.element(mask), same(maskElement));
      final fades = find.descendant(
        of: find.byType(AppHeaderTransition),
        matching: find.byType(FadeTransition),
      );
      expect(find.ancestor(of: mask, matching: fades), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final reducedMotion in [false, true]) {
    testWidgets(
      'selection header fades for 300ms with an unfaded mask (reduced: $reducedMotion)',
      (tester) async {
        late StateSetter update;
        var selecting = false;
        var normalBuilds = 0;
        var selectionBuilds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reducedMotion),
              child: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  final selected = selecting;
                  return Align(
                    alignment: Alignment.topCenter,
                    child: AppHeaderTransition(
                      child: TopPageHeader(
                        key: ValueKey(selected),
                        useSafeAreaTop: false,
                        topCapsuleTitle: selected ? 'Selected 1' : 'Library',
                        titleWidget: Builder(
                          builder: (_) {
                            if (selected) {
                              selectionBuilds++;
                            } else {
                              normalBuilds++;
                            }
                            return Text(selected ? 'Batch actions' : 'Browse');
                          },
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        final mask = find.byType(AppEdgeFadeMask);
        expect(mask, findsOneWidget);
        final maskElement = tester.element(mask);
        update(() => selecting = true);
        await tester.pump();
        if (!reducedMotion) {
          final builds = (normalBuilds, selectionBuilds);
          final halfFade = kAppFadeDuration ~/ 2;
          await tester.pump(halfFade);
          final fades = find.descendant(
            of: find.byType(AppHeaderTransition),
            matching: find.byWidgetPredicate(
              (widget) => widget is FadeTransition,
            ),
          );
          expect(fades, findsNWidgets(2));
          for (final fade in tester.widgetList<FadeTransition>(fades)) {
            expect(
              fade.opacity.value,
              closeTo(kAppFadeCurve.transform(0.5), 0.001),
            );
          }
          expect((normalBuilds, selectionBuilds), builds);
          expect(mask, findsOneWidget);
          expect(find.ancestor(of: mask, matching: fades), findsNothing);
          await tester.pump(kAppFadeDuration - halfFade);
        }
        await tester.pump(const Duration(milliseconds: 1));
        expect(find.text('Browse'), findsNothing);
        expect(find.text('Batch actions'), findsOneWidget);
        expect(mask, findsOneWidget);
        // Reverse before the previous outgoing entry has finished.
        update(() => selecting = false);
        await tester.pump();
        await tester.pump(kAppFadeDuration ~/ 2);
        if (!reducedMotion) {
          expect(mask, findsOneWidget);
          expect(tester.element(mask), same(maskElement));
        }
        update(() => selecting = true);
        await tester.pumpAndSettle();
        expect(mask, findsOneWidget);
        expect(find.byType(TopPageHeader), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('header boundary enables glass without changing body capsules', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
        ),
        home: Scaffold(
          body: Column(
            children: [
              TopPageHeader(
                title: 'Header',
                useSafeAreaTop: false,
                leading: HeaderFloatingButton(
                  key: const ValueKey('transparent-header'),
                  backgroundOpacity: 0,
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.add),
                  ),
                ),
                trailing: HeaderFloatingButton(
                  key: const ValueKey('partial-header'),
                  backgroundOpacity: 0.5,
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.close),
                  ),
                ),
              ),
              const HeaderFloatingSurface(
                key: ValueKey('body-capsule'),
                child: Text('Body'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(AppGlassSurface), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('body-capsule')),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('transparent-header')),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    expect(
      tester
          .widget<AppGlassSurface>(
            find.descendant(
              of: find.byKey(const ValueKey('partial-header')),
              matching: find.byType(AppGlassSurface),
            ),
          )
          .backgroundColor
          .a,
      0.5,
    );
  });

  testWidgets('header safe area and margins block input behind its controls', (
    tester,
  ) async {
    var bodyTaps = 0;
    var buttonTaps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 600),
            padding: EdgeInsets.only(top: 24),
          ),
          child: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => bodyTaps++,
                  child: const SizedBox.expand(),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: TopPageHeader(
                    title: 'Title',
                    leading: IconButton(
                      key: const ValueKey('header-back'),
                      onPressed: () => buttonTaps++,
                      icon: const Icon(Icons.arrow_back),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(TopPageHeader));
    for (final point in [
      const Offset(4, 8),
      Offset(rect.right - 2, rect.center.dy),
      Offset(rect.center.dx, rect.bottom - 1),
    ]) {
      await tester.tapAt(point);
    }
    expect(bodyTaps, 0);
    await tester.tap(find.byKey(const ValueKey('header-back')));
    expect(buttonTaps, 1);
    await tester.tapAt(Offset(rect.center.dx, rect.bottom + 10));
    expect(bodyTaps, 1);
  });

  for (final glassEnabled in [false, true]) {
    testWidgets('header button uses one circular clip, glass=$glassEnabled', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            extensions: [
              AppDesignTokens.light.copyWith(barGlassEnabled: glassEnabled),
            ],
          ),
          home: Scaffold(
            body: Center(
              child: HeaderFloatingButton(
                followBarGlass: true,
                child: IconButton(
                  onPressed: () => taps++,
                  icon: const Icon(Icons.settings_rounded),
                ),
              ),
            ),
          ),
        ),
      );
      final button = find.byType(HeaderFloatingButton);
      final clip = find.descendant(of: button, matching: find.byType(ClipRRect));
      expect(clip, findsOneWidget);
      final rect = tester.getRect(button);
      await tester.tapAt(rect.topLeft + const Offset(2, 2));
      await tester.tapAt(rect.bottomRight - const Offset(2, 2));
      expect(taps, 0);
      await tester.tapAt(rect.center);
      expect(taps, 1);
      if (glassEnabled) {
        final filter = find.byType(BackdropFilter);
        expect(find.descendant(of: clip, matching: filter), findsOneWidget);
        expect(
          find.ancestor(of: filter, matching: find.byType(ClipPath)),
          findsNothing,
        );
      }
    });
  }

  testWidgets('single-row collapse reuses its glass row and fades the action', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const actionKey = ValueKey('collapse-action');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView.builder(
                controller: controller,
                itemCount: 100,
                itemExtent: 40,
                itemBuilder: (_, index) => Text('item $index'),
              ),
              TopPageHeader(
                title: 'Title',
                collapseController: controller,
                trailing: const SizedBox(key: actionKey, width: 40, height: 40),
              ),
            ],
          ),
        ),
      ),
    );
    final row = find.descendant(
      of: find.byType(TopPageHeader),
      matching: find.byType(BackdropGroup),
    );
    final original = tester.widget<BackdropGroup>(row);
    bool ignoring() => tester
        .widget<IgnorePointer>(
          find
              .ancestor(
                of: find.byKey(actionKey),
                matching: find.byType(IgnorePointer),
              )
              .first,
        )
        .ignoring;
    double opacity() => tester
        .widget<FadeTransition>(
          find.ancestor(
            of: find.byKey(actionKey),
            matching: find.byType(FadeTransition),
          ).first,
        )
        .opacity
        .value;
    expect(ignoring(), isFalse);
    expect(opacity(), 1);
    for (var offset = 8.0; offset <= 64; offset += 8) {
      controller.jumpTo(offset);
      await tester.pump();
      expect(tester.widget<BackdropGroup>(row), same(original));
    }
    expect(opacity(), lessThan(1));
    expect(ignoring(), isTrue);
  });

  testWidgets(
    'scrolling rebuilds only changing header geometry',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      const additionalChild = SizedBox(key: ValueKey('header-extra'));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
          ),
          home: Scaffold(
            body: Stack(
              children: [
                ListView.builder(
                  controller: controller,
                  itemExtent: 80,
                  itemCount: 100,
                  itemBuilder: (_, index) => Text('item $index'),
                ),
                TopPageHeader(
                  topCapsuleTitle: 'Library',
                  topRowTrailing: const HeaderFloatingButton(
                    child: Icon(Icons.folder_outlined),
                  ),
                  title: 'Actions',
                  collapseController: controller,
                  additionalChild: additionalChild,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final expandedHeight = tester.getSize(find.byType(TopPageHeader)).height;
      final headerFilters = find.descendant(
        of: find.byType(TopPageHeader),
        matching: find.byType(BackdropFilter),
      );
      final topFilter = tester.renderObject<RenderBackdropFilter>(
        find.descendant(
          of: find.byType(HeaderTopCapsule),
          matching: find.byType(BackdropFilter),
        ),
      );
      final rowFilter = tester.renderObject<RenderBackdropFilter>(
        headerFilters.last,
      );
      final topButtonFilter = tester.renderObject<RenderBackdropFilter>(
        find.descendant(
          of: find.byType(HeaderFloatingButton),
          matching: find.byType(BackdropFilter),
        ),
      );
      final rowKey = rowFilter.backdropKey;
      final topKey = topFilter.backdropKey;
      expect(rowKey, isNotNull);
      expect(topKey, isNotNull);
      expect(topKey, isNot(same(rowKey)));
      expect(topButtonFilter.backdropKey, same(topKey));
      final geometryElement = tester.element(
        find.byWidgetPredicate(
          (widget) =>
              widget is AnimatedBuilder && widget.child == additionalChild,
        ),
      );
      var geometryBuilds = 0;
      var capsuleBuilds = 0;
      final previousCallback = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousCallback?.call(element, builtOnce);
        if (element == geometryElement) geometryBuilds++;
        if (element.widget is HeaderTopCapsule) capsuleBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);

      for (var offset = 8.0; offset <= 80; offset += 8) {
        controller.jumpTo(offset);
        await tester.pump();
        expect(rowFilter.backdropKey, same(rowKey));
        expect(topFilter.backdropKey, same(topKey));
        expect(topButtonFilter.backdropKey, same(topKey));
      }
      expect(geometryBuilds, greaterThan(0));
      expect(capsuleBuilds, 0);
      final collapsedHeight = tester.getSize(find.byType(TopPageHeader)).height;
      expect(collapsedHeight, lessThan(expandedHeight));

      geometryBuilds = 0;
      for (var offset = 100.0; offset <= 500; offset += 20) {
        controller.jumpTo(offset);
        await tester.pump();
      }
      expect(geometryBuilds, 0);
      expect(
        tester.getSize(find.byType(TopPageHeader)).height,
        collapsedHeight,
      );

      // Scrolling back to the top expands the header again.
      controller.jumpTo(0);
      await tester.pump();
      expect(tester.getSize(find.byType(TopPageHeader)).height, expandedHeight);
      expect(capsuleBuilds, 0);
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );

  Widget header({
    required int trailingButtons,
    int actionButtons = 4,
    ValueChanged<int>? onAction,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: TopPageHeader(
          topCapsuleTitle: 'Library',
          titleWidget: HeaderActionPill(
            children: List.generate(
              actionButtons,
              (index) => IconButton(
                key: ValueKey('action_$index'),
                onPressed: () => onAction?.call(index),
                icon: const Icon(Icons.add),
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: HeaderActionPill.buttonConstraints,
              ),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < trailingButtons; index++) ...[
                if (index != 0) TopPageHeader.buttonGap,
                HeaderFloatingButton(
                  child: IconButton(
                    onPressed: () {},
                    icon: const Icon(Icons.search),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('portrait action pill matches the circular header buttons', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final taps = <int>[];
    await tester.pumpWidget(
      header(trailingButtons: 3, actionButtons: 3, onAction: taps.add),
    );

    expect(tester.takeException(), isNull);
    final first = tester.getRect(find.byKey(const ValueKey('action_0')));
    final second = tester.getRect(find.byKey(const ValueKey('action_1')));
    final last = tester.getRect(find.byKey(const ValueKey('action_2')));
    final trailing = tester.getSize(find.byType(HeaderFloatingButton).first);
    expect(trailing, const Size.square(38));
    expect(first.height, trailing.height);
    expect(first.size, const Size(38, 38));
    expect(second.left - first.right, 0);
    expect(last.left - second.right, 0);
    final surface = find.descendant(
      of: find.byType(HeaderActionPill),
      matching: find.byType(HeaderFloatingSurface),
    );
    final surfaceRect = tester.getRect(surface);
    expect(surfaceRect.size, const Size(3 * 38, 38));
    expect(first.left, surfaceRect.left);
    expect(first.top, surfaceRect.top);
    expect(first.bottom, surfaceRect.bottom);
    expect(last.right, surfaceRect.right);
    await tester.tapAt(first.topLeft + const Offset(2, 2));
    await tester.tapAt(first.topRight + const Offset(-2, 2));
    expect(taps, isEmpty);
    await tester.tapAt(first.centerLeft + const Offset(4, 0));
    await tester.tapAt(first.centerRight - const Offset(4, 0));
    expect(taps, [0, 0]);
  });

  for (final width in [270.0, 290.0]) {
    testWidgets(
      'action pill fits $width wide content without shrinking buttons',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 300));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(header(trailingButtons: 3));

        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey('action_0'))),
          const Size(38, 38),
        );
        final viewport = find.descendant(
          of: find.byType(HeaderActionPill),
          matching: find.byType(SingleChildScrollView),
        );
        await tester.drag(viewport, const Offset(-100, 0));
        await tester.pumpAndSettle();
        final lastAction = tester.getRect(
          find.byKey(const ValueKey('action_3')),
        );
        final firstTrailing = tester.getRect(
          find.byType(HeaderFloatingButton).first,
        );
        expect(lastAction.right, lessThan(firstTrailing.left));
        expect(firstTrailing.left - lastAction.right, closeTo(6, 0.01));

        await tester.binding.setSurfaceSize(const Size(510, 600));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(const ValueKey('action_0'))),
          const Size(38, 38),
        );
        expect(viewport, findsNothing);
      },
    );
  }

  testWidgets(
    'split library action pill uses the space before trailing buttons',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(349.5, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(header(trailingButtons: 4, actionButtons: 3));

      expect(tester.takeException(), isNull);
      final first = tester.getRect(find.byKey(const ValueKey('action_0')));
      final second = tester.getRect(find.byKey(const ValueKey('action_1')));
      final last = tester.getRect(find.byKey(const ValueKey('action_2')));
      final surface = tester.getRect(
        find.descendant(
          of: find.byType(HeaderActionPill),
          matching: find.byType(HeaderFloatingSurface),
        ),
      );
      final trailing = tester.getRect(find.byType(HeaderFloatingButton).first);
      expect(first.width, 38);
      expect(second.width, closeTo(first.width, 0.01));
      expect(last.width, closeTo(first.width, 0.01));
      expect(second.left - first.right, closeTo(0, 0.01));
      expect(last.left - second.right, closeTo(0, 0.01));
      expect(trailing.left - surface.right, greaterThanOrEqualTo(6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'TopPageHeader leading back buttons show a circular highlight on Windows',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: TopPageHeader(
              icon: Icons.tune_rounded,
              title: 'Settings',
              leading: IconButton(
                onPressed: () {},
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
          ),
        ),
      );

      final backButtonFinder = find.byType(IconButton);
      final backIconFinder = find.byIcon(Icons.arrow_back_rounded);
      final theme = Theme.of(tester.element(backIconFinder));
      final ink = tester.widget<InkWell>(
        find.descendant(of: backButtonFinder, matching: find.byType(InkWell)),
      );
      final factory = ink.splashFactory! as AppTapHighlightFactory;
      expect(factory.showQuickTap, isTrue);
      expect(factory.animateRipple, isFalse);
      expect(ink.customBorder, isA<CircleBorder>());
      expect(
        ink.overlayColor!.resolve({WidgetState.hovered})!.a,
        greaterThan(0),
      );
      final iconBounds = tester.getRect(backIconFinder);
      final dynamic material = Material.of(tester.element(backIconFinder));
      Iterable<InteractiveInkFeature> visibleInk() =>
          (material.debugInkFeatures as List<InkFeature>? ?? [])
              .whereType<InteractiveInkFeature>()
              .where((feature) => feature.color.a > 0);

      final press = await tester.startGesture(tester.getCenter(backButtonFinder));
      await tester.pump(const Duration(milliseconds: 32));
      expect(visibleInk(), isNotEmpty);
      expect(tester.getRect(backIconFinder), iconBounds);
      await press.up();
      await tester.pumpAndSettle();
      expect(visibleInk(), isEmpty);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(backButtonFinder));
      await tester.pumpAndSettle();

      expect(tester.getRect(backIconFinder), iconBounds);
      expect(
        IconTheme.of(tester.element(backIconFinder)).color,
        theme.colorScheme.primary,
      );
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'swapping collapseController or collapseDistance does not trigger setState during build',
    (tester) async {
      final firstController = ScrollController(initialScrollOffset: 56);
      final secondController = ScrollController();
      addTearDown(firstController.dispose);
      addTearDown(secondController.dispose);

      Widget buildPage({
        required ScrollController controller,
        required double distance,
      }) => MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView.builder(
                key: ObjectKey(controller),
                controller: controller,
                itemCount: 30,
                itemExtent: 48,
                itemBuilder: (_, index) => Text('Item $index'),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: TopPageHeader(
                  title: 'Library',
                  trailing: const Icon(Icons.more_horiz_rounded),
                  collapseController: controller,
                  collapseDistance: distance,
                ),
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(
        buildPage(controller: firstController, distance: 56),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        buildPage(controller: secondController, distance: 56),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      secondController.jumpTo(28);
      await tester.pump();
      await tester.pumpWidget(
        buildPage(controller: secondController, distance: 28),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TopPageHeader with empty titleWidget keeps leading HeaderFloatingButton aligned left',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TopPageHeader(
              useSafeAreaTop: false,
              titleWidget: const SizedBox.shrink(),
              leading: HeaderFloatingButton(
                child: IconButton(
                  key: const ValueKey('detail_back_button'),
                  onPressed: () {},
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HeaderFloatingButton(
                    child: IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.edit_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final backRect = tester.getRect(
        find.ancestor(
          of: find.byKey(const ValueKey('detail_back_button')),
          matching: find.byType(HeaderFloatingButton),
        ),
      );
      expect(backRect.left, closeTo(AppPageHeaderMetrics.padding.left, 0.01));
      expect(backRect.width, closeTo(38, 0.01));
    },
  );

  testWidgets(
    'HeaderActionPill button hover and press highlights are inset circles while hit area stays unchanged',
    (tester) async {
      final captureKey = GlobalKey();
      final taps = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            platform: TargetPlatform.windows,
          ),
          home: RepaintBoundary(
            key: captureKey,
            child: Scaffold(
              body: TopPageHeader(
                useSafeAreaTop: false,
                topCapsuleTitle: 'Selection',
                titleWidget: HeaderActionPill(
                  children: [
                    for (var i = 0; i < 3; i++)
                      IconButton(
                        key: ValueKey('pill_btn_$i'),
                        onPressed: () => taps.add(i),
                        icon: const Icon(Icons.star_outline_rounded),
                        iconSize: 20,
                        padding: EdgeInsets.zero,
                        constraints: HeaderActionPill.buttonConstraints,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final buttonFinder = find.byKey(const ValueKey('pill_btn_1'));
      final buttonRect = tester.getRect(buttonFinder);
      expect(buttonRect.size, const Size(38, 38));

      final ink = tester.widget<InkWell>(
        find.descendant(of: buttonFinder, matching: find.byType(InkWell)),
      );
      final shape = ink.customBorder!;
      final localBounds = Offset.zero & buttonRect.size;
      final pathBounds = shape.getOuterPath(localBounds).getBounds();
      final expectedDiameter =
          buttonRect.height - HeaderActionPill.highlightInset * 2;
      expect(pathBounds.width, closeTo(expectedDiameter, 0.01));
      expect(pathBounds.height, closeTo(expectedDiameter, 0.01));
      expect(pathBounds.center, localBounds.center);
      expect(pathBounds.top, closeTo(HeaderActionPill.highlightInset, 0.01));
      expect(
        localBounds.bottom - pathBounds.bottom,
        closeTo(HeaderActionPill.highlightInset, 0.01),
      );

      Future<int> pixelAt(Offset globalPoint) async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = boundary.toImageSync();
        try {
          final bytes = (await tester.runAsync(image.toByteData))!;
          final local = boundary.globalToLocal(globalPoint);
          return bytes.getUint32(
            (local.dy.floor() * image.width + local.dx.floor()) * 4,
          );
        } finally {
          image.dispose();
        }
      }

      // Sample points inside the circle (clear of the icon), in the top border
      // margin, and in the horizontal hit margin outside the circle.
      final insideCircle = buttonRect.center + const Offset(13, 0);
      final topInsetGap = Offset(buttonRect.center.dx, buttonRect.top + 2);
      final leftHitMargin = Offset(buttonRect.left + 2, buttonRect.center.dy);
      final rightHitMargin = Offset(buttonRect.right - 2, buttonRect.center.dy);

      final restInside = await pixelAt(insideCircle);
      final restTopGap = await pixelAt(topInsetGap);
      final restLeftMargin = await pixelAt(leftHitMargin);

      // Hovering in the outer horizontal hit margin still activates the button
      // and paints a centered inset circle highlight only inside the circle.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: leftHitMargin);
      await tester.pumpAndSettle();
      expect(await pixelAt(insideCircle), isNot(restInside));
      expect(await pixelAt(topInsetGap), restTopGap);
      expect(await pixelAt(leftHitMargin), restLeftMargin);

      // Pressing in the outer horizontal hit margin triggers tap highlight
      // inside the circle only and fires onPressed without shrinking hit area.
      final press = await tester.startGesture(leftHitMargin);
      await tester.pump();
      expect(await pixelAt(insideCircle), isNot(restInside));
      expect(await pixelAt(topInsetGap), restTopGap);
      expect(await pixelAt(leftHitMargin), restLeftMargin);
      await press.up();
      await tester.pumpAndSettle();

      await tester.tapAt(rightHitMargin);
      await tester.pumpAndSettle();
      expect(taps, [1, 1]);
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'HeaderFloatingButton hover and press highlights are inset circles while hit area stays 38x38',
    (tester) async {
      final captureKey = GlobalKey();
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            platform: TargetPlatform.windows,
          ),
          home: RepaintBoundary(
            key: captureKey,
            child: Scaffold(
              body: TopPageHeader(
                useSafeAreaTop: false,
                topCapsuleTitle: 'Selection',
                titleWidget: const SizedBox.shrink(),
                trailing: HeaderFloatingButton(
                  child: IconButton(
                    key: const ValueKey('floating_close_btn'),
                    onPressed: () => taps++,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final buttonFinder = find.byKey(const ValueKey('floating_close_btn'));
      final buttonRect = tester.getRect(buttonFinder);
      expect(buttonRect.size, const Size(38, 38));

      final ink = tester.widget<InkWell>(
        find.descendant(of: buttonFinder, matching: find.byType(InkWell)),
      );
      final shape = ink.customBorder!;
      expect(shape, isA<CircleBorder>());
      final localBounds = Offset.zero & buttonRect.size;
      final pathBounds = shape.getOuterPath(localBounds).getBounds();
      final expectedDiameter =
          buttonRect.height - HeaderFloatingButton.highlightInset * 2;
      expect(pathBounds.width, closeTo(expectedDiameter, 0.01));
      expect(pathBounds.height, closeTo(expectedDiameter, 0.01));
      expect(pathBounds.center, localBounds.center);
      expect(
        pathBounds.top,
        closeTo(HeaderFloatingButton.highlightInset, 0.01),
      );

      Future<int> pixelAt(Offset globalPoint) async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = boundary.toImageSync();
        try {
          final bytes = (await tester.runAsync(image.toByteData))!;
          final local = boundary.globalToLocal(globalPoint);
          return bytes.getUint32(
            (local.dy.floor() * image.width + local.dx.floor()) * 4,
          );
        } finally {
          image.dispose();
        }
      }

      final insideCircle = buttonRect.center + const Offset(12, 0);
      final topInsetGap = Offset(buttonRect.center.dx, buttonRect.top + 2);
      final leftEdgeHit = Offset(buttonRect.left + 2, buttonRect.center.dy);

      final restInside = await pixelAt(insideCircle);
      final restTopGap = await pixelAt(topInsetGap);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: leftEdgeHit);
      await tester.pumpAndSettle();
      expect(await pixelAt(insideCircle), isNot(restInside));
      expect(await pixelAt(topInsetGap), restTopGap);

      final press = await tester.startGesture(leftEdgeHit);
      await tester.pump();
      expect(await pixelAt(insideCircle), isNot(restInside));
      expect(await pixelAt(topInsetGap), restTopGap);
      await press.up();
      await tester.pumpAndSettle();
      expect(taps, 1);
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'two-row header with subtitle avoids overflow when expanded and collapsed across text scales',
    (tester) async {
      for (final scale in [1.0, 1.5]) {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: defaultTargetPlatform),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: Stack(
                  children: [
                    ListView.builder(
                      controller: controller,
                      itemCount: 30,
                      itemExtent: 48,
                      itemBuilder: (_, index) => Text('Item $index'),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: TopPageHeader(
                        topCapsuleTitle: 'Library',
                        title: 'Section Title',
                        subtitle: '12 items',
                        collapseController: controller,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Section Title'), findsOneWidget);
        expect(find.text('12 items'), findsOneWidget);
        expect(tester.takeException(), isNull);

        controller.jumpTo(120);
        await tester.pumpAndSettle();
        expect(find.text('Section Title'), findsOneWidget);
        expect(find.text('12 items'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'HeaderActionPill expandToFill reaches trailing capsule and promotes buttons to labeled capsules when width allows',
    (tester) async {
      final taps = <String>[];
      Widget buildAdaptiveHeader({double textScale = 1.0}) => MaterialApp(
        theme: ThemeData(platform: defaultTargetPlatform),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: TopPageHeader(
              useSafeAreaTop: false,
              topCapsuleTitle: 'Library',
              titleWidget: HeaderActionPill(
                shrinkSpacingToFit: true,
                expandToFill: true,
                children: [
                  UnifiedPopupMenuButton<int>(
                    key: const ValueKey('adaptive_add'),
                    tooltip: 'Add',
                    triggerBuilder: (context, onPressed) =>
                        HeaderActionPill.buildAdaptiveTrigger(
                          context,
                          icon: const Icon(Icons.add_rounded),
                          label: 'Add',
                          onPressed: onPressed,
                        ),
                    entries: const [
                      UnifiedMenuEntry<int>.action(value: 1, label: 'Folder'),
                    ],
                    onSelected: (_) {},
                  ),
                  IconButton(
                    key: const ValueKey('adaptive_edit'),
                    onPressed: () => taps.add('edit'),
                    icon: const Icon(Icons.edit_rounded),
                    tooltip: 'Edit',
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    constraints: HeaderActionPill.buttonConstraints,
                  ),
                  IconButton(
                    key: const ValueKey('adaptive_batch'),
                    onPressed: () => taps.add('batch'),
                    icon: const Icon(Icons.cloud_download_rounded),
                    tooltip: 'Batch fill',
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    constraints: HeaderActionPill.buttonConstraints,
                  ),
                ],
              ),
              trailing: HeaderActionPill(
                children: [
                  IconButton(
                    key: const ValueKey('trailing_search'),
                    onPressed: () {},
                    icon: const Icon(Icons.search_rounded),
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    constraints: HeaderActionPill.buttonConstraints,
                  ),
                  IconButton(
                    key: const ValueKey('trailing_sort'),
                    onPressed: () {},
                    icon: const Icon(Icons.sort_rounded),
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    constraints: HeaderActionPill.buttonConstraints,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1. Wide layout: all three buttons show icon left + text right and cap
      //    at their natural icon+text width without excess blank space.
      await tester.binding.setSurfaceSize(const Size(760, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildAdaptiveHeader());
      expect(tester.takeException(), isNull);

      final leftPill = find.byType(HeaderActionPill).first;
      final rightPill = find.byType(HeaderActionPill).last;
      final leftSurface = tester.getRect(
        find.descendant(
          of: leftPill,
          matching: find.byType(HeaderFloatingSurface),
        ),
      );
      final rightSurface = tester.getRect(
        find.descendant(
          of: rightPill,
          matching: find.byType(HeaderFloatingSurface),
        ),
      );
      expect(rightSurface.left - leftSurface.right, greaterThan(6));

      for (final (keyName, iconData, label) in const [
        ('adaptive_add', Icons.add_rounded, 'Add'),
        ('adaptive_edit', Icons.edit_rounded, 'Edit'),
        ('adaptive_batch', Icons.cloud_download_rounded, 'Batch fill'),
      ]) {
        final button = find.byKey(ValueKey(keyName));
        final iconFinder = find.descendant(
          of: button,
          matching: find.byIcon(iconData),
        );
        final labelFinder = find.descendant(
          of: button,
          matching: find.text(label),
        );
        expect(iconFinder, findsOneWidget);
        expect(labelFinder, findsOneWidget);
        expect(
          find.descendant(of: button, matching: find.byType(Tooltip)),
          findsNothing,
        );
        final iconRect = tester.getRect(iconFinder);
        final labelRect = tester.getRect(labelFinder);
        final buttonRect = tester.getRect(button);
        expect(iconRect.right, lessThan(labelRect.left));
        // Button hugs icon + label tightly instead of adding excessive padding.
        expect(iconRect.left - buttonRect.left, lessThanOrEqualTo(16));
        expect(buttonRect.right - labelRect.right, lessThanOrEqualTo(16));
        final ink = tester.widget<InkWell>(
          find.descendant(of: button, matching: find.byType(InkWell)),
        );
        expect(ink.customBorder, HeaderActionPill.capsuleHighlightShape);
        final bounds = Offset.zero & tester.getSize(button);
        final pathBounds = ink.customBorder!.getOuterPath(bounds).getBounds();
        expect(
          pathBounds.width,
          closeTo(bounds.width - HeaderActionPill.highlightInset * 2, 0.01),
        );
        expect(
          pathBounds.height,
          closeTo(bounds.height - HeaderActionPill.highlightInset * 2, 0.01),
        );
      }
      expect(
        find.descendant(of: leftPill, matching: find.byType(VerticalDivider)),
        findsNWidgets(2),
      );
      // Button widths adapt to label length rather than forcing uniform slots.
      final wideAddRect = tester.getRect(find.byKey(const ValueKey('adaptive_add')));
      final wideEditRect = tester.getRect(find.byKey(const ValueKey('adaptive_edit')));
      final wideBatchRect = tester.getRect(find.byKey(const ValueKey('adaptive_batch')));
      expect(wideBatchRect.width, greaterThan(wideEditRect.width));
      expect(wideEditRect.width, greaterThan(wideAddRect.width));
      // Tapping near the far-left and far-right capsule ends triggers onPressed.
      await tester.tapAt(wideEditRect.centerLeft + const Offset(8, 0));
      await tester.tapAt(wideEditRect.centerRight - const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(taps, ['edit', 'edit']);
      taps.clear();

      // 2. Medium layout: prioritizes showing every label that can fit (both
      //    Add and Edit show labels while longer Batch fill stays compact 38px).
      await tester.binding.setSurfaceSize(const Size(440, 300));
      await tester.pumpWidget(buildAdaptiveHeader());
      expect(tester.takeException(), isNull);
      expect(find.text('Add'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Batch fill'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('adaptive_add')),
          matching: find.byType(Tooltip),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('adaptive_edit')),
          matching: find.byType(Tooltip),
        ),
        findsNothing,
      );
      final mediumBatch = find.byKey(const ValueKey('adaptive_batch'));
      expect(tester.widget<IconButton>(mediumBatch).tooltip, 'Batch fill');
      final mediumEditRect = tester.getRect(find.byKey(const ValueKey('adaptive_edit')));
      final mediumBatchRect = tester.getRect(mediumBatch);
      expect(mediumEditRect.width, greaterThan(mediumBatchRect.width));
      expect(mediumBatchRect.width, closeTo(38, 0.5));
      await tester.tapAt(mediumBatchRect.center);
      await tester.pumpAndSettle();
      expect(taps, ['batch']);
      taps.clear();

      // 3. Narrow layout: labels hide cleanly when none fit and buttons stay
      //    at compact 38px icon width without exceeding trailing capsule gap.
      await tester.binding.setSurfaceSize(const Size(260, 300));
      await tester.pumpWidget(buildAdaptiveHeader());
      expect(tester.takeException(), isNull);

      final narrowLeft = tester.getRect(
        find.descendant(
          of: leftPill,
          matching: find.byType(HeaderFloatingSurface),
        ),
      );
      final narrowRight = tester.getRect(
        find.descendant(
          of: rightPill,
          matching: find.byType(HeaderFloatingSurface),
        ),
      );
      expect(narrowRight.left - narrowLeft.right, greaterThanOrEqualTo(6));
      expect(find.text('Add'), findsNothing);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Batch fill'), findsNothing);
      final narrowEdit = find.byKey(const ValueKey('adaptive_edit'));
      expect(tester.widget<IconButton>(narrowEdit).tooltip, 'Edit');
      final narrowEditRect = tester.getRect(narrowEdit);
      expect(narrowEditRect.width, closeTo(38, 0.5));
      await tester.tapAt(narrowEditRect.center);
      await tester.pumpAndSettle();
      expect(taps, ['edit']);
      taps.clear();

      // 4. Large text scale drops labels that no longer fit without overflow.
      await tester.binding.setSurfaceSize(const Size(560, 300));
      await tester.pumpWidget(buildAdaptiveHeader(textScale: 2.0));
      expect(tester.takeException(), isNull);
      expect(find.text('Batch fill'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Android HeaderFloatingButton and HeaderActionPill expand outer touch targets while keeping 38dp visual size',
    (tester) async {
      var leadingTaps = 0;
      var actionTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: TopPageHeader(
                    useSafeAreaTop: false,
                    leading: HeaderFloatingButton(
                      child: IconButton(
                        key: const ValueKey('outer_leading'),
                        onPressed: () => leadingTaps++,
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    ),
                    title: 'Header',
                    trailing: HeaderActionPill(
                      children: [
                        IconButton(
                          key: const ValueKey('outer_action'),
                          onPressed: () => actionTaps++,
                          icon: const Icon(Icons.search_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final leadingRect = tester.getRect(find.byType(HeaderFloatingButton));
      final pillRect = tester.getRect(find.byType(HeaderActionPill));
      expect(leadingRect.size, const Size.square(38));
      expect(pillRect.height, 38);

      // Tap 3dp above and 3dp below the 38dp buttons.
      await tester.tapAt(leadingRect.topCenter - const Offset(0, 3));
      await tester.tapAt(leadingRect.bottomCenter + const Offset(0, 3));
      await tester.tapAt(pillRect.topCenter - const Offset(0, 3));
      await tester.tapAt(pillRect.bottomCenter + const Offset(0, 3));
      await tester.pumpAndSettle();
      expect(leadingTaps, 2);
      expect(actionTaps, 2);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Android header expanded overflow does not steal taps from additionalChild below',
    (tester) async {
      var leadingTaps = 0;
      var childTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: TopPageHeader(
                    useSafeAreaTop: false,
                    leading: HeaderFloatingButton(
                      child: IconButton(
                        onPressed: () => leadingTaps++,
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    ),
                    title: 'Header',
                    additionalChild: SizedBox(
                      height: 36,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => childTaps++,
                        child: const Center(child: Text('Extra bar')),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final leadingRect = tester.getRect(find.byType(HeaderFloatingButton));
      // Tap 2dp below the leading button, directly inside additionalChild's top edge.
      await tester.tapAt(leadingRect.bottomCenter + const Offset(0, 2));
      await tester.pumpAndSettle();
      expect(childTaps, 1);
      expect(leadingTaps, 0);
    },
    variant: kAndroidPlatform,
  );
}
