import 'dart:async';
import 'dart:ui' as ui;

import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/app/presentation/routed_playback_dock_host.dart';
import 'support/app_runtime_test_fixture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _oldHeader = Color(0xff00ff00);
const _newHeader = Color(0xffffff00);

class _HeaderPaintProbe extends CustomPainter {
  _HeaderPaintProbe(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.red);
  }

  @override
  bool shouldRepaint(_HeaderPaintProbe oldDelegate) => false;
}

Widget _page(String name, Color body, Color header, {VoidCallback? onTap}) =>
    Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: [
          AppPageContentTransition(child: ColoredBox(color: body)),
          Positioned(
            top: 32,
            left: 0,
            right: 0,
            height: 56,
            child: AppPageHeaderTransition(
              child: GestureDetector(
                onTap: onTap,
                child: ColoredBox(key: ValueKey('$name-header'), color: header),
              ),
            ),
          ),
        ],
      ),
    );

Future<List<Color>> _pixels(
  WidgetTester tester,
  GlobalKey key,
  List<Offset> points,
) async => (await tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final image = await boundary.toImage();
  final bytes = (await image.toByteData())!;
  final colors = points.map((point) {
    final offset = (point.dy.floor() * image.width + point.dx.floor()) * 4;
    return Color.fromARGB(
      bytes.getUint8(offset + 3),
      bytes.getUint8(offset),
      bytes.getUint8(offset + 1),
      bytes.getUint8(offset + 2),
    );
  }).toList();
  image.dispose();
  return colors;
}))!;

void main() {
  testWidgets(
    'selection and browse headers fade glass with their controls in both directions',
    (tester) async {
      final selected = ValueNotifier(false);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
          ),
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: selected,
              builder: (_, selecting, _) => AppHeaderTransition(
                child: TopPageHeader(
                  key: ValueKey(selecting),
                  topCapsuleTitle: selecting ? 'Select' : 'Browse',
                  title: 'Actions',
                ),
              ),
            ),
          ),
        ),
      );

      void checkGlass(bool mode, double progress) {
        final header = find.byKey(ValueKey(mode));
        final opacity = kAppFadeCurve.transform(progress);
        final expected = (2 * opacity - 1).clamp(0.0, 1.0);
        final glass = tester.widgetList<AppGlassSurface>(
          find.descendant(of: header, matching: find.byType(AppGlassSurface)),
        );
        expect(glass, isNotEmpty);
        for (final surface in glass) {
          expect(surface.blurProgress, closeTo(expected, 0.001));
        }
        for (final filter in tester.widgetList<BackdropFilter>(
          find.descendant(of: header, matching: find.byType(BackdropFilter)),
        )) {
          expect(filter.enabled, expected > 0);
        }
      }

      await tester.pumpAndSettle();
      for (final mode in [true, false]) {
        selected.value = mode;
        await tester.pump();
        for (var tick = 1; tick <= 3; tick++) {
          await tester.pump(kAppFadeDuration ~/ 4);
          checkGlass(!mode, 1 - tick / 4);
          checkGlass(mode, tick / 4);
        }
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey(!mode)), findsNothing);
        checkGlass(mode, 1);
      }
      selected.value = true;
      await tester.pump();
      await tester.pump(kAppFadeDuration ~/ 4);
      selected.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(TopPageHeader), findsOneWidget);
      checkGlass(false, 1);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Windows selection header fades at its own paint origin',
    (tester) async {
      final selected = ValueNotifier(false);
      final tab = ValueNotifier(0);
      addTearDown(selected.dispose);
      addTearDown(tab.dispose);
      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Padding(
            padding: const EdgeInsets.only(top: 30),
            child: AppFadeThroughIndexedStack.lazy(
              indexListenable: tab,
              itemCount: 1,
              separateHeader: true,
              itemBuilder: (_, _) => Align(
                alignment: Alignment.topCenter,
                child: ValueListenableBuilder<bool>(
                  valueListenable: selected,
                  builder: (_, selecting, _) => AppHeaderTransition(
                    child: SizedBox(
                      key: ValueKey(selecting),
                      width: 400,
                      height: 88,
                      child: Text(selecting ? 'Select multiple' : 'Playlist'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      OpacityLayer modeFadeLayer(bool selecting) {
        final header = find.byKey(ValueKey(selecting));
        expect(tester.getTopLeft(header).dy, 30);
        final fade = find.byWidgetPredicate(
          (widget) =>
              widget is FadeTransition &&
              widget.child?.key == ValueKey(selecting),
        );
        return tester.renderObject<RenderAnimatedOpacity>(fade).debugLayer!
            as OpacityLayer;
      }

      expect(modeFadeLayer(false).engineLayer, isA<ui.OffsetEngineLayer>());
      for (final selecting in [true, false]) {
        selected.value = selecting;
        await tester.pump();
        await tester.pump(kAppFadeDuration ~/ 2);
        for (final mode in [false, true]) {
          final layer = modeFadeLayer(mode);
          expect(layer.alpha, inExclusiveRange(0, 255));
          expect(layer.engineLayer, isA<ui.OpacityEngineLayer>());
        }
        await tester.pumpAndSettle();
        expect(
          modeFadeLayer(selecting).engineLayer,
          isA<ui.OffsetEngineLayer>(),
        );
      }
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'retained tabs and child routes blur content behind the header',
    (tester) async {
      final surface = GlobalKey();
      final navigator = GlobalKey<NavigatorState>();
      final index = ValueNotifier(0);
      final outerIndex = ValueNotifier(0);
      addTearDown(index.dispose);
      addTearDown(outerIndex.dispose);
      tester.view.devicePixelRatio = 1.25;
      tester.view.physicalSize = const Size(1000, 750);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const titleKey = ValueKey('glass_title');
      const searchKey = ValueKey('glass_search');
      Widget page({bool childRoute = false}) => Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            const AppPageContentTransition(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: ColoredBox(color: Colors.black)),
                  Expanded(child: ColoredBox(color: Colors.white)),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: TopPageHeader(
                leading: childRoute ? const BackButton() : null,
                titleWidget: const HeaderTopCapsule(
                  key: titleKey,
                  title: 'Page',
                ),
                additionalChild: childRoute
                    ? const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: HeaderFloatingSurface(
                          key: searchKey,
                          child: SizedBox.expand(),
                        ),
                      )
                    : null,
              ),
            ),
          ],
        ),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            navigatorKey: navigator,
            theme: ThemeData(
              platform: defaultTargetPlatform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(
                    platform: TargetPlatform.windows,
                  ),
                },
              ),
              extensions: [
                AppDesignTokens.light.copyWith(barGlassEnabled: true),
              ],
            ),
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: outerIndex,
              itemCount: 1,
              separateHeader: true,
              itemBuilder: (_, _) => AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 2,
                separateHeader: true,
                itemBuilder: (_, _) => page(),
              ),
            ),
          ),
        ),
      );
      Future<void> expectBlur(Key key) async {
        final bar = tester.getRect(find.byKey(key).last);
        final pixels = await _pixels(tester, surface, [
          Offset(380, bar.center.dy),
          Offset(398, bar.center.dy),
          Offset(402, bar.center.dy),
          Offset(420, bar.center.dy),
        ]);
        final contrast = pixels[3].r - pixels[0].r;
        expect(contrast, greaterThan(1 / 255));
        expect(pixels[2].r - pixels[1].r, lessThan(contrast * 0.75));

        // Scene captures don't use the on-screen raster cache. Verify the
        // settled backdrop can't be rasterized without its surrounding page.
        final backdrops = tester.layers.whereType<BackdropFilterLayer>();
        expect(backdrops, isNotEmpty);
        for (final backdrop in backdrops) {
          for (
            var layer = backdrop.parent;
            layer != null;
            layer = layer.parent
          ) {
            if (layer is OpacityLayer && layer.alpha == 255) {
              expect(layer.engineLayer, isNot(isA<ui.OpacityEngineLayer>()));
            }
          }
        }
      }

      await tester.pumpAndSettle();
      await expectBlur(titleKey);
      int activeTitleFilters() => tester
          .renderObjectList<RenderBackdropFilter>(
            find.descendant(
              of: find.byKey(titleKey),
              matching: find.byType(BackdropFilter),
            ),
          )
          .where((filter) => filter.enabled)
          .length;

      expect(activeTitleFilters(), 1);
      index.value = 1;
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byKey(titleKey), findsNWidgets(2));
      expect(activeTitleFilters(), lessThanOrEqualTo(1));
      await tester.pumpAndSettle();
      await expectBlur(titleKey);
      unawaited(
        navigator.currentState!.push(
          buildAppPageRoute<void>(
            context: navigator.currentContext!,
            child: page(childRoute: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final route = ModalRoute.of(tester.element(find.byKey(searchKey)))!;
      await tester.pump(route.transitionDuration ~/ 2);
      expect(find.byKey(titleKey), findsNWidgets(2));
      expect(activeTitleFilters(), lessThanOrEqualTo(1));
      await tester.pumpAndSettle();
      await expectBlur(titleKey);
      await expectBlur(searchKey);
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(route.reverseTransitionDuration ~/ 2);
      expect(activeTitleFilters(), lessThanOrEqualTo(1));
      await tester.pumpAndSettle();
      await expectBlur(titleKey);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'search capsules follow the bar glass preference without changing input',
    (tester) async {
      final controller = TextEditingController(text: 'Retained query');
      final focus = FocusNode();
      final enabled = ValueNotifier(false);
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      addTearDown(enabled.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (_, value, child) => MaterialApp(
            theme: ThemeData(
              extensions: [
                AppDesignTokens.light.copyWith(barGlassEnabled: value),
              ],
            ),
            home: child,
          ),
          child: AppSearchPageScaffold<int>(
            controller: controller,
            focusNode: focus,
            hintText: 'Search',
            onChanged: (_) {},
            onSubmitted: (_) {},
            onCloseOrClear: () {},
            body: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final value in [false, true, false]) {
        enabled.value = value;
        await tester.pumpAndSettle();
        expect(
          find.byType(BackdropFilter),
          value ? findsWidgets : findsNothing,
        );
        expect(
          tester
              .widgetList<AppGlassSurface>(find.byType(AppGlassSurface))
              .map((surface) => surface.enabled),
          everyElement(value),
        );
        expect(find.text('Retained query'), findsOneWidget);
        expect(controller.text, 'Retained query');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final (brightness, sharedMask) in [
    for (final brightness in Brightness.values)
      for (final sharedMask in [false, true]) (brightness, sharedMask),
  ]) {
    testWidgets(
      'top capsule fades toward the page color while collapsing in $brightness (shared mask: $sharedMask)',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final surface = GlobalKey();
        final theme = ThemeData(
          brightness: brightness,
          extensions: [
            (brightness == Brightness.dark
                    ? AppDesignTokens.dark
                    : AppDesignTokens.light)
                .copyWith(barGlassEnabled: true),
          ],
        );
        final header = TopPageHeader(
          useSafeAreaTop: false,
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          topCapsuleTitle: 'Library',
          title: 'Actions',
          collapseController: controller,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: MaterialApp(
              theme: theme,
              home: Scaffold(
                backgroundColor: theme.colorScheme.surface,
                body: Stack(
                  children: [
                    ListView(
                      controller: controller,
                      children: const [SizedBox(height: 2000)],
                    ),
                    if (sharedMask)
                      AppHeaderTransition(child: header)
                    else
                      header,
                  ],
                ),
              ),
            ),
          ),
        );
        Future<Color> capsulePixel() async {
          final rect = tester.getRect(find.byType(HeaderTopCapsule));
          return (await _pixels(tester, surface, [
            Offset(rect.center.dx, rect.top + 8),
          ])).single;
        }

        final expanded = await capsulePixel();
        for (final progress in [0.25, 0.5, 0.75, 0.95, 1.0, 0.5, 0.0]) {
          controller.jumpTo(56 * progress);
          await tester.pump();
          final actual = await capsulePixel();
          final expected = Color.lerp(
            expanded,
            theme.colorScheme.surface,
            Curves.easeIn.transform(progress),
          )!;
          for (final (value, target) in [
            (actual.r, expected.r),
            (actual.g, expected.g),
            (actual.b, expected.b),
          ]) {
            expect(value, closeTo(target, 0.02), reason: 'Collapse $progress');
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  for (final (brightness, showFadeMask) in [
    for (final brightness in Brightness.values)
      for (final showFadeMask in [false, true]) (brightness, showFadeMask),
  ]) {
    testWidgets(
      'glass header keeps its tint continuous through route header fades in $brightness (mask: $showFadeMask)',
      (tester) async {
        final navigator = GlobalKey<NavigatorState>();
        final surface = GlobalKey();
        var headerPaints = 0;
        final backdrop = showFadeMask
            ? const ColoredBox(color: Colors.blue)
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width:
                        AppPageHeaderMetrics.padding.left +
                        AppPageHeaderMetrics.buttonSize / 2,
                    child: const ColoredBox(color: Colors.black),
                  ),
                  const Expanded(child: ColoredBox(color: Colors.white)),
                ],
              );
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: MaterialApp(
              navigatorKey: navigator,
              theme: ThemeData(
                brightness: brightness,
                platform: defaultTargetPlatform,
                extensions: [
                  (brightness == Brightness.dark
                          ? AppDesignTokens.dark
                          : AppDesignTokens.light)
                      .copyWith(barGlassEnabled: true),
                ],
              ),
              builder: (_, child) => AppPageTransitionHost(child: child!),
              home: Scaffold(backgroundColor: Colors.blue, body: backdrop),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final detailPage = Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              AppPageContentTransition(child: backdrop),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: TopPageHeader(
                  showFadeMask: showFadeMask,
                  titleWidget: const SizedBox.shrink(),
                  leading: HeaderFloatingButton(
                    backgroundOpacity: 0.5,
                    child: showFadeMask
                        ? const SizedBox.shrink()
                        : CustomPaint(
                            size: const Size(12, 12),
                            painter: _HeaderPaintProbe(() => headerPaints++),
                          ),
                  ),
                ),
              ),
            ],
          ),
        );
        PageRouteBuilder<void> route() => buildAppPageRoute<void>(
          context: navigator.currentContext!,
          separateHeader: true,
          slide: false,
          child: detailPage,
        );
        final detail = route();
        unawaited(navigator.currentState!.push(detail));
        await tester.pump();
        await tester.pump();
        expect(detail.animation!.value, 0);
        if (!showFadeMask) {
          expect(
            headerPaints,
            1,
            reason: 'Record the header before its first transition tick.',
          );
        }
        final samples = <({double progress, List<Color> pixels})>[];
        Future<void> sampleTint() async {
          final progress = kAppFadeCurve.transform(detail.animation!.value);
          final center = tester.getCenter(find.byType(HeaderFloatingButton));
          final pixels = await _pixels(tester, surface, [
            if (!showFadeMask) center + const Offset(0, -11),
            center,
          ]);
          samples.add((progress: progress, pixels: pixels));
        }

        for (final milliseconds in [75, 75, 75, 45, 15, 15]) {
          await tester.pump(Duration(milliseconds: milliseconds));
          await sampleTint();
        }
        await tester.pumpAndSettle();
        await sampleTint();
        final settled = samples.last.pixels;
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump();
        for (final milliseconds in [15, 15, 45, 75, 75]) {
          await tester.pump(Duration(milliseconds: milliseconds));
          await sampleTint();
        }
        for (final sample in samples) {
          for (var index = 0; index < settled.length; index++) {
            final expected = Color.lerp(
              showFadeMask ? Colors.blue : Colors.white,
              settled[index],
              sample.progress,
            )!;
            expect(
              sample.pixels[index].r,
              closeTo(expected.r, 0.02),
              reason: 'Progress ${sample.progress}',
            );
            expect(
              sample.pixels[index].g,
              closeTo(expected.g, 0.02),
              reason: 'Progress ${sample.progress}',
            );
            expect(
              sample.pixels[index].b,
              closeTo(expected.b, 0.02),
              reason: 'Progress ${sample.progress}',
            );
          }
        }
        await tester.pumpAndSettle();
        await tester.pump(Duration.zero);
        if (!showFadeMask) {
          final interrupted = route();
          unawaited(navigator.currentState!.push(interrupted));
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          final center = tester.getCenter(find.byType(HeaderFloatingButton));
          final points = [center + const Offset(0, -11), center];
          final before = await _pixels(tester, surface, points);
          navigator.currentState!.pop();
          await tester.pump();
          expect(await _pixels(tester, surface, points), before);
          await tester.pumpAndSettle();
          await tester.pump(Duration.zero);
        }
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'route header stays fixed and crossfades on push and pop',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final surface = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            navigatorKey: navigator,
            theme: ThemeData(
              platform: defaultTargetPlatform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: _page('home', Colors.blue, _oldHeader),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final detail = buildAppPageRoute<void>(
        context: navigator.currentContext!,
        separateHeader: true,
        child: _page('detail', Colors.blue, _newHeader),
      );
      unawaited(navigator.currentState!.push(detail));
      await tester.pump();
      await tester.pump();

      Future<void> expectFixedCrossfadingHeader() async {
        final headerRect = tester.getRect(
          find.byKey(const ValueKey('detail-header')),
        );
        expect(headerRect.left, 0);
        final progress = kAppFadeCurve.transform(detail.animation!.value);
        final pixels = await _pixels(tester, surface, [
          const Offset(40, 50),
          const Offset(760, 50),
          const Offset(40, 140),
          const Offset(760, 140),
        ]);
        // The incoming page can shade the background independently of the
        // fixed headers. Sample the backdrop at both x positions.
        for (var i = 0; i < 2; i++) {
          final pixel = pixels[i];
          final expected = Color.alphaBlend(
            _newHeader.withValues(alpha: progress),
            Color.alphaBlend(
              _oldHeader.withValues(alpha: 1 - progress),
              pixels[i + 2],
            ),
          );
          expect(pixel.r, closeTo(expected.r, 0.02));
          expect(pixel.g, closeTo(expected.g, 0.02));
          expect(pixel.b, closeTo(expected.b, 0.02));
        }
      }

      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 75));
        await expectFixedCrossfadingHeader();
      }
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 75));
        await expectFixedCrossfadingHeader();
      }
      await tester.pumpAndSettle();
      await tester.pump(Duration.zero);
      expect(find.byKey(const ValueKey('detail-header')), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'transparent header blocks sibling input within its live bounds',
    (tester) async {
      var bodyPointers = 0;
      var bodyGestures = 0;
      var bodySignals = 0;
      var controlTaps = 0;
      var height = 96.0;
      var visible = true;
      Widget page() => MaterialApp(
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              Listener(
                onPointerDown: (_) => bodyPointers++,
                onPointerSignal: (_) => bodySignals++,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => bodyGestures++,
                  onLongPress: () => bodyGestures++,
                  onSecondaryTap: () => bodyGestures++,
                  onVerticalDragUpdate: (_) => bodyGestures++,
                  child: const SizedBox.expand(),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Offstage(
                  offstage: !visible,
                  child: AppPageHeaderTransition(
                    child: SizedBox(
                      height: height,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          key: const ValueKey('header-control'),
                          onPressed: () => controlTaps++,
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(page());
      const gap = Offset(400, 40);
      await tester.tapAt(gap);
      await tester.longPressAt(gap);
      await tester.tapAt(gap, buttons: kSecondaryMouseButton);
      await tester.dragFrom(gap, const Offset(0, 100));
      await tester.sendEventToBinding(
        const PointerScrollEvent(position: gap, scrollDelta: Offset(0, 100)),
      );
      await tester.tap(find.byKey(const ValueKey('header-control')));
      await tester.pump();
      expect(controlTaps, 1);
      expect(bodyPointers, 0);
      expect(bodyGestures, 0);
      expect(bodySignals, 0);

      height = 24;
      await tester.pumpWidget(page());
      await tester.tapAt(gap);
      expect(bodyGestures, 1);
      visible = false;
      await tester.pumpWidget(page());
      await tester.tapAt(const Offset(400, 8));
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 8),
          scrollDelta: Offset(0, 100),
        ),
      );
      expect(bodyGestures, 2);
      expect(bodySignals, 1);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final (platform, reducedMotion) in [
    for (final platform in [TargetPlatform.android, TargetPlatform.windows])
      for (final reducedMotion in [false, true]) (platform, reducedMotion),
  ]) {
    testWidgets(
      'instant search header fades behind work details on $platform (reduced: $reducedMotion)',
      (tester) async {
        final navigator = GlobalKey<NavigatorState>();
        final surface = GlobalKey();
        final controller = TextEditingController();
        final focus = FocusNode();
        final tab = ValueNotifier(0);
        addTearDown(controller.dispose);
        addTearDown(focus.dispose);
        addTearDown(tab.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: MaterialApp(
              navigatorKey: navigator,
              theme: ThemeData(
                platform: platform,
                pageTransitionsTheme: const PageTransitionsTheme(
                  builders: {
                    TargetPlatform.android: AppPageTransitionsBuilder(),
                    TargetPlatform.windows: AppPageTransitionsBuilder(),
                  },
                ),
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: reducedMotion),
                child: AppPageTransitionHost(
                  child: AppFadeThroughIndexedStack.lazy(
                    indexListenable: tab,
                    itemCount: 1,
                    separateHeader: true,
                    itemBuilder: (_, _) => child!,
                  ),
                ),
              ),
              home: _page('home', Colors.red, _oldHeader),
            ),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              duration: Duration.zero,
              child: AppSearchPageScaffold<int>(
                controller: controller,
                focusNode: focus,
                hintText: 'Search',
                categories: const [AppSearchCategory(value: 0, label: 'All')],
                selectedCategory: 0,
                onCategorySelected: (_) {},
                onChanged: (_) {},
                onSubmitted: (_) {},
                onCloseOrClear: () {},
                controlsOverlay: const SizedBox(
                  height: 88,
                  child: ColoredBox(color: _oldHeader),
                ),
                body: const ColoredBox(color: Colors.red),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final mask = find.byKey(const ValueKey('app_search_top_fade_mask'));
        final maskRect = tester.getRect(mask);
        final decoration =
            tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: mask,
                        matching: find.byType(DecoratedBox),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        final gradient = decoration.gradient! as LinearGradient;
        final position = (50 - maskRect.top) / maskRect.height;
        final stops = gradient.stops!;
        final segment = stops
            .indexWhere((stop) => stop >= position)
            .clamp(1, stops.length - 1);
        final maskColor = Color.lerp(
          gradient.colors[segment - 1],
          gradient.colors[segment],
          (position - stops[segment - 1]) /
              (stops[segment] - stops[segment - 1]),
        )!;
        final detail = buildAppPageRoute<void>(
          context: navigator.currentContext!,
          separateHeader: true,
          child: _page('detail', Colors.blue, _newHeader),
        );
        unawaited(navigator.currentState!.push(detail));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        final sampled = await _pixels(tester, surface, [
          const Offset(790, 50),
          const Offset(790, 140),
        ]);
        final incoming = kAppFadeCurve.transform(detail.animation!.value);
        final maskedBody = Color.alphaBlend(
          maskColor.withValues(alpha: maskColor.a * (1 - incoming)),
          sampled.last,
        );
        final expected = Color.alphaBlend(
          _newHeader.withValues(alpha: incoming),
          Color.alphaBlend(
            _oldHeader.withValues(alpha: 1 - incoming),
            maskedBody,
          ),
        );
        expect(sampled.first.r, closeTo(expected.r, 0.02));
        expect(sampled.first.g, greaterThan(0.6));
        expect(sampled.first.b, lessThan(0.4));
        await tester.pumpAndSettle();
        // This area belongs only to the search header, outside the detail header.
        expect(
          (await _pixels(tester, surface, [const Offset(790, 10)])).single,
          const Color(0xff2196f3),
        );
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(
          (await _pixels(tester, surface, [const Offset(790, 50)])).single,
          _oldHeader,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('header opacity recovers after hiding and repeated resizes', (
    tester,
  ) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    final surface = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: surface,
        child: MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
            ),
          ),
          builder: (_, child) => AppPageTransitionHost(child: child!),
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xffff0000)),
                Positioned(
                  top: 32,
                  left: 0,
                  right: 0,
                  height: 56,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: visible,
                    child: const AppPageHeaderTransition(
                      child: ColoredBox(color: _oldHeader),
                    ),
                    builder: (_, value, child) => AnimatedOpacity(
                      opacity: value ? 1 : 0,
                      duration: kAppFadeDuration,
                      curve: kAppFadeCurve,
                      child: child,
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
    for (var cycle = 0; cycle < 3; cycle++) {
      visible.value = false;
      await tester.pumpAndSettle();
      tester.view.physicalSize = cycle.isEven
          ? const Size(600, 800)
          : const Size(800, 600);
      await tester.pumpAndSettle();
      expect(
        (await _pixels(tester, surface, [const Offset(8, 50)])).single,
        const Color(0xffff0000),
      );
      visible.value = true;
      await tester.pump();
      await tester.pump(kAppFadeDuration ~/ 2);
      final middle = (await _pixels(tester, surface, [
        const Offset(8, 50),
      ])).single;
      expect(middle.g, closeTo(kAppFadeCurve.transform(0.5), 0.02));
      await tester.pumpAndSettle();
      expect(
        (await _pixels(tester, surface, [const Offset(8, 50)])).single,
        _oldHeader,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (platform, separateHeader) in [
    for (final platform in [TargetPlatform.android, TargetPlatform.windows])
      for (final separated in [false, true]) (platform, separated),
  ]) {
    testWidgets(
      'headers crossfade in place above opaque sliding bodies ($platform, separate: $separateHeader)',
      (tester) async {
        final navigator = GlobalKey<NavigatorState>();
        final surface = GlobalKey();
        var taps = 0;
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: MaterialApp(
              navigatorKey: navigator,
              theme: ThemeData(
                platform: platform,
                pageTransitionsTheme: const PageTransitionsTheme(
                  builders: {
                    TargetPlatform.android: AppPageTransitionsBuilder(),
                    TargetPlatform.windows: AppPageTransitionsBuilder(),
                  },
                ),
              ),
              builder: (_, child) => AppPageTransitionHost(child: child!),
              home: _page('old', Colors.red, _oldHeader),
            ),
          ),
        );
        final route = buildAppPageRoute<void>(
          context: navigator.currentContext!,
          separateHeader: separateHeader,
          child: _page('new', Colors.blue, _newHeader, onTap: () => taps++),
        );
        unawaited(navigator.currentState!.push(route));
        await tester.pump();
        await tester.pump();
        final header = find.byKey(const ValueKey('new-header'));
        final headerRect = tester.getRect(header);
        for (final elapsed in [50, 50, 50]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(tester.getRect(header), headerRect);
          final colors = await _pixels(tester, surface, [
            const Offset(8, 50),
            const Offset(790, 50),
            const Offset(790, 140),
          ]);
          expect(colors.last, const Color(0xff2196f3));
          final incoming = kAppFadeCurve.transform(route.animation!.value);
          final expected = Color.alphaBlend(
            _newHeader.withValues(alpha: incoming),
            Color.alphaBlend(
              _oldHeader.withValues(alpha: 1 - incoming),
              colors.last,
            ),
          );
          expect(colors[1].r, closeTo(expected.r, 0.02));
          expect(colors[1].g, closeTo(expected.g, 0.02));
          expect(colors[1].b, closeTo(expected.b, 0.02));
          expect(
            colors.take(2).every((color) => color.g > 0.6 && color.b < 0.4),
            isTrue,
            reason: '$colors',
          );
        }
        await tester.pumpAndSettle();
        await tester.tap(header);
        expect(taps, 1);
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(header), headerRect);
        final colors = await _pixels(tester, surface, [
          const Offset(8, 50),
          const Offset(790, 50),
        ]);
        expect(
          colors.every((color) => color.g > 0.6 && color.b < 0.4),
          isTrue,
          reason: '$colors',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('old-header')), findsOneWidget);
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              separateHeader: separateHeader,
              child: _page('interrupted', Colors.blue, _newHeader),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 75));
        final beforeReverse = (await _pixels(tester, surface, [
          const Offset(790, 50),
        ])).single;
        navigator.currentState!.pop();
        await tester.pump();
        final afterReverse = (await _pixels(tester, surface, [
          const Offset(790, 50),
        ])).single;
        expect(afterReverse, beforeReverse);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('interrupted-header')), findsNothing);
        expect(find.byKey(const ValueKey('old-header')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'header foreground respects ancestor opacity and popup coverage',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final navigator = GlobalKey<NavigatorState>();
      final surface = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: fixture.build(
            RoutedPlaybackDockHost(
              navigatorKey: navigator,
              enabled: false,
              builder: (_, observer, geometry, wrapNavigator) => MaterialApp(
                navigatorKey: navigator,
                navigatorObservers: [observer],
                theme: ThemeData(
                  pageTransitionsTheme: const PageTransitionsTheme(
                    builders: {
                      TargetPlatform.android: AppPageTransitionsBuilder(),
                    },
                  ),
                ),
                builder: (context, child) => wrapNavigator(context, child!),
                home: const Scaffold(
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: Colors.red),
                      Positioned(
                        top: 32,
                        left: 0,
                        right: 0,
                        height: 56,
                        child: Opacity(
                          opacity: 0.25,
                          child: AppPageHeaderTransition(
                            child: ColoredBox(color: _oldHeader),
                          ),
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
      await tester.pumpAndSettle();
      final initial = (await _pixels(tester, surface, [
        const Offset(8, 50),
      ])).single;
      expect(
        initial.g,
        closeTo(
          Color.alphaBlend(_oldHeader.withValues(alpha: 0.25), Colors.red).g,
          0.02,
        ),
      );
      unawaited(
        showGeneralDialog<void>(
          useRootNavigator: false,
          context: navigator.currentContext!,
          transitionDuration: kAppFadeDuration,
          pageBuilder: (_, animation, secondary) =>
              const ColoredBox(color: Color(0xffff00ff)),
        ),
      );
      await tester.pumpAndSettle();
      final covered = (await _pixels(tester, surface, [
        const Offset(8, 50),
      ])).single;
      expect(covered, const Color(0xffff00ff));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      final restored = (await _pixels(tester, surface, [
        const Offset(8, 50),
      ])).single;
      expect(restored, initial);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('tab headers crossfade in place above sliding page backgrounds', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    final surface = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: surface,
        child: MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: selected,
            itemCount: 2,
            separateHeader: true,
            itemBuilder: (_, index) => _page(
              '$index',
              index == 0 ? Colors.red : Colors.blue,
              index == 0 ? _oldHeader : _newHeader,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    selected.value = 1;
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final incomingRect = tester.getRect(find.byKey(const ValueKey('1-header')));
    expect(incomingRect.left, 0);
    final colors = await _pixels(tester, surface, [
      const Offset(8, 50),
      const Offset(790, 50),
    ]);
    expect(
      colors.every((color) => color.g > 0.6 && color.b < 0.4),
      isTrue,
      reason: '$colors',
    );
    await tester.pumpAndSettle();
    selected.value = 0;
    await tester.pump();
    await tester.pump();
    await tester.pump(kAppFadeDuration ~/ 2);
    final returningRect = tester.getRect(
      find.byKey(const ValueKey('0-header')),
    );
    expect(returningRect.left, 0);
    final returningColors = await _pixels(tester, surface, [
      const Offset(8, 50),
      const Offset(790, 50),
      const Offset(8, 140),
    ]);
    final incoming = kAppSpringCurve.transform(0.5);
    final expected = Color.alphaBlend(
      _oldHeader.withValues(alpha: incoming),
      Color.alphaBlend(
        _newHeader.withValues(alpha: 1 - incoming),
        returningColors.last,
      ),
    );
    expect(returningColors.first.r, closeTo(expected.r, 0.02));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'multi-select top capsule blurs scrolled content behind it when bar glass is enabled',
    (tester) async {
      final surface = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            theme: ThemeData(
              platform: defaultTargetPlatform,
              extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
            ),
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  const Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: ColoredBox(color: Colors.black)),
                      Expanded(child: ColoredBox(color: Colors.white)),
                    ],
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: AppHeaderTransition(
                      child: TopPageHeader(
                        key: const ValueKey('batch_header'),
                        useSafeAreaTop: false,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        topCapsuleTitle: '选择模式',
                        topCapsuleData: '已选 1 项',
                        titleWidget: const SizedBox.shrink(),
                        leading: HeaderActionPill(
                          children: [
                            IconButton(
                              onPressed: () {},
                              icon: const Icon(Icons.play_arrow_rounded),
                            ),
                          ],
                        ),
                        trailing: HeaderFloatingButton(
                          child: IconButton(
                            onPressed: () {},
                            icon: const Icon(Icons.close_rounded),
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
      await tester.pumpAndSettle();

      final capsuleRect = tester.getRect(find.byType(HeaderTopCapsule));
      final pixels = await _pixels(tester, surface, [
        Offset(380, capsuleRect.center.dy),
        Offset(398, capsuleRect.center.dy),
        Offset(402, capsuleRect.center.dy),
        Offset(420, capsuleRect.center.dy),
      ]);
      final contrast = pixels[3].r - pixels[0].r;
      expect(contrast, greaterThan(1 / 255));
      expect(
        pixels[2].r - pixels[1].r,
        lessThan(contrast * 0.75),
        reason: 'Top capsule must blur the seam, pixels=$pixels',
      );
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'first-row header button tooltip paints above second header row on tabs and child routes',
    (tester) async {
      const tooltipColor = Color(0xff00ff00);
      const secondRowColor = Color(0xff0000ff);
      final surface = GlobalKey();
      final navigator = GlobalKey<NavigatorState>();
      final tab = ValueNotifier<int>(0);
      addTearDown(tab.dispose);

      Widget twoRowHeaderPage(String prefix) => Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            const AppPageContentTransition(
              child: ColoredBox(color: Colors.white),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                useSafeAreaTop: false,
                topCapsuleTitle: '$prefix-title',
                topRowTrailing: HeaderFloatingButton(
                  child: IconButton(
                    key: ValueKey('$prefix-row1-btn'),
                    tooltip: '$prefix-tooltip',
                    onPressed: () {},
                    icon: const Icon(Icons.dns_rounded),
                  ),
                ),
                titleWidget: SizedBox(
                  key: ValueKey('$prefix-row2'),
                  width: double.infinity,
                  height: 38,
                  child: const ColoredBox(color: secondRowColor),
                ),
              ),
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            navigatorKey: navigator,
            theme: ThemeData(
              platform: defaultTargetPlatform,
              tooltipTheme: const TooltipThemeData(
                waitDuration: Duration(milliseconds: 50),
                decoration: BoxDecoration(color: tooltipColor),
                textStyle: TextStyle(color: tooltipColor),
                padding: EdgeInsets.symmetric(horizontal: 24, vertical: 10),
              ),
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: tab,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, index) => twoRowHeaderPage('tab$index'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(400, 400));

      Future<void> expectTooltipAboveSecondRow(String prefix) async {
        final button = find.byKey(ValueKey('$prefix-row1-btn'));
        final secondRow = find.byKey(ValueKey('$prefix-row2'));
        await mouse.moveTo(tester.getCenter(button));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        final tooltipFinder = find.text('$prefix-tooltip');
        expect(tooltipFinder, findsOneWidget);
        final tooltipRect = tester.getRect(tooltipFinder);
        final secondRowRect = tester.getRect(secondRow);
        final overlap = tooltipRect.intersect(secondRowRect);
        expect(
          overlap.isEmpty,
          isFalse,
          reason:
              'Expected tooltip $tooltipRect to overlap second row $secondRowRect',
        );
        final sampled = (await _pixels(tester, surface, [
          overlap.center,
        ])).single;
        expect(
          sampled,
          tooltipColor,
          reason:
              'Tooltip for $prefix should paint above second row at ${overlap.center}',
        );
        await mouse.moveTo(const Offset(400, 400));
        await tester.pumpAndSettle();
      }

      await expectTooltipAboveSecondRow('tab0');

      tab.value = 1;
      await tester.pumpAndSettle();
      await expectTooltipAboveSecondRow('tab1');

      unawaited(
        navigator.currentState!.push(
          buildAppPageRoute<void>(
            context: navigator.currentContext!,
            child: twoRowHeaderPage('child'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectTooltipAboveSecondRow('child');

      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await expectTooltipAboveSecondRow('tab1');

      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'light glass header row 1 stays light during selection and tab transitions',
    (tester) async {
      final surface = GlobalKey();
      final selected = ValueNotifier(false);
      final tab = ValueNotifier(0);
      addTearDown(selected.dispose);
      addTearDown(tab.dispose);
      final theme = ThemeData(
        brightness: Brightness.light,
        platform: defaultTargetPlatform,
        extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
      );

      Widget buildTab(int idx) => Scaffold(
        backgroundColor: theme.colorScheme.surface,
        body: Stack(
          fit: StackFit.expand,
          children: [
            AppPageContentTransition(
              child: ColoredBox(color: theme.colorScheme.surface),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<bool>(
                valueListenable: selected,
                builder: (_, selecting, _) => AppHeaderTransition(
                  child: TopPageHeader(
                    key: ValueKey('header-$idx-$selecting'),
                    useSafeAreaTop: false,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    topCapsuleTitle: selecting ? 'Select' : 'Tab $idx',
                    title: 'Row 2',
                  ),
                ),
              ),
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            theme: theme,
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: tab,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, idx) => buildTab(idx),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> checkHeaderNotDark(String phase) async {
        final row1Rect = tester.getRect(find.byType(HeaderTopCapsule).last);
        final row2Rect = tester.getRect(
          find.byType(HeaderFloatingSurface).last,
        );
        final samples = await _pixels(tester, surface, [
          Offset(row1Rect.center.dx, row1Rect.top + 8),
          Offset(row2Rect.center.dx, row2Rect.top + 8),
        ]);
        for (var i = 0; i < samples.length; i++) {
          final c = samples[i];
          expect(
            c.a,
            closeTo(1.0, 0.01),
            reason:
                '$phase row${i + 1} punched alpha hole: $c (row1=${samples[0]}, row2=${samples[1]})',
          );
          expect(
            c.r,
            greaterThan(0.75),
            reason:
                '$phase row${i + 1} turned dark: $c (row1=${samples[0]}, row2=${samples[1]})',
          );
          expect(
            c.g,
            greaterThan(0.75),
            reason:
                '$phase row${i + 1} turned dark: $c (row1=${samples[0]}, row2=${samples[1]})',
          );
          expect(
            c.b,
            greaterThan(0.75),
            reason:
                '$phase row${i + 1} turned dark: $c (row1=${samples[0]}, row2=${samples[1]})',
          );
        }
      }

      await checkHeaderNotDark('settled');

      // 1. Enter & exit multi-select mode.
      for (final mode in [true, false]) {
        selected.value = mode;
        await tester.pump();
        for (var step = 1; step <= 8; step++) {
          await tester.pump(const Duration(milliseconds: 25));
          await checkHeaderNotDark('select=$mode step=$step');
        }
        await tester.pumpAndSettle();
      }

      // 2. Switch tabs (with AppHeaderTransition).
      tab.value = 1;
      await tester.pump();
      await tester.pump();
      var sawTwoHeaders = false;
      for (var step = 1; step <= 12; step++) {
        await tester.pump(const Duration(milliseconds: 25));
        if (find.byType(HeaderTopCapsule).evaluate().length == 2) {
          sawTwoHeaders = true;
        }
        await checkHeaderNotDark('tabSwitch step=$step');
      }
      expect(sawTwoHeaders, isTrue);
      await tester.pumpAndSettle();

      // 3. Also test standalone TopPageHeader (without AppHeaderTransition, e.g. My/Settings).
      final standaloneTab = ValueNotifier(0);
      final standaloneNav = GlobalKey<NavigatorState>();
      addTearDown(standaloneTab.dispose);
      Widget buildStandaloneTab(int idx) => Scaffold(
        backgroundColor: theme.colorScheme.surface,
        body: Stack(
          fit: StackFit.expand,
          children: [
            AppPageContentTransition(
              child: ColoredBox(color: theme.colorScheme.surface),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                key: ValueKey('standalone-$idx'),
                useSafeAreaTop: false,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                topCapsuleTitle: 'Standalone $idx',
                title: 'Row 2',
              ),
            ),
          ],
        ),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            navigatorKey: standaloneNav,
            theme: theme,
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: standaloneTab,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, idx) => buildStandaloneTab(idx),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await checkHeaderNotDark('standalone-settled');
      standaloneTab.value = 1;
      await tester.pump();
      await tester.pump();
      var sawTwoStandalone = false;
      for (var step = 1; step <= 12; step++) {
        await tester.pump(const Duration(milliseconds: 25));
        if (find.byType(HeaderTopCapsule).evaluate().length == 2) {
          sawTwoStandalone = true;
        }
        await checkHeaderNotDark('standalone-tabSwitch step=$step');
      }
      expect(sawTwoStandalone, isTrue);
      await tester.pumpAndSettle();

      // 4. Route push/pop on standalone TopPageHeader over light surface.
      unawaited(
        standaloneNav.currentState!.push(
          buildAppPageRoute<void>(
            context: standaloneNav.currentContext!,
            separateHeader: true,
            child: buildStandaloneTab(99),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      for (var step = 1; step <= 12; step++) {
        await tester.pump(const Duration(milliseconds: 25));
        await checkHeaderNotDark('standalone-routePush step=$step');
      }
      await tester.pumpAndSettle();
      standaloneNav.currentState!.pop();
      await tester.pump();
      await tester.pump();
      for (var step = 1; step <= 12; step++) {
        await tester.pump(const Duration(milliseconds: 25));
        await checkHeaderNotDark('standalone-routePop step=$step');
      }
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );
}
