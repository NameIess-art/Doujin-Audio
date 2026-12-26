import 'dart:ui' as ui;

import 'support/test_helpers.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/desktop_main_navigation.dart';
import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/playlist_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'navigation rail blocks its transparent padding only on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await AppPreferences.init();
        final i18n = AppLanguageProvider();
        final activePage = ValueNotifier(0);
        final iconKeys = List.generate(
          MainDestinationType.values.length,
          (_) => GlobalKey(),
        );
        final destinations = resolveMainDestinations(
          showLocalLibrary: true,
          showAsmrOne: true,
        );
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          i18n.dispose();
          activePage.dispose();
        });
        var collapsed = false;
        var backgroundEvents = 0;
        var floatingRequests = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (_) => backgroundEvents++,
                      onPointerMove: (_) => backgroundEvents++,
                      onPointerSignal: (_) => backgroundEvents++,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: DesktopMainNavigation(
                        i18n: i18n,
                        overlaySessions: const [],
                        destinations: destinations,
                        isMenuCollapsed: collapsed,
                        activePageIndex: activePage,
                        menuIconKeys: iconKeys,
                        menuIconLinks: List.generate(
                          MainDestinationType.values.length,
                          (_) => LayerLink(),
                        ),
                        collapseOffset: (_, _) => Offset.zero,
                        onSwitchPage: (index) => activePage.value = index,
                        onToggleMenu: () =>
                            setState(() => collapsed = !collapsed),
                        onOpenFloatingPlayer: () => floatingRequests++,
                        playbackGeometryKey: GlobalKey(),
                        onReportPlaybackRect:
                            ({
                              required dockCollapsed,
                              required dockAreaWidth,
                              required expandedDockWidth,
                            }) {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final floatingPlayer = find.byKey(
          const ValueKey('open_floating_player'),
        );
        if (platform == TargetPlatform.windows) {
          final navMenu = find.byTooltip(
            i18n.tr('sidebar_collapse'),
          );
          final floatingIcon = find.descendant(
            of: floatingPlayer,
            matching: find.byType(Icon),
          );
          expect(
            tester.getCenter(floatingIcon).dx,
            tester.getCenter(navMenu).dx,
          );
          expect(tester.getSize(floatingPlayer).height, 44);
          await tester.tapAt(
            tester.getTopLeft(floatingPlayer) + const Offset(2, 2),
          );
          expect(floatingRequests, 1);
          expect(find.text(i18n.tr('open_floating_player')), findsOneWidget);
          await tester.tap(floatingPlayer);
          expect(floatingRequests, 2);
        } else {
          expect(floatingPlayer, findsNothing);
        }
        expect(find.byType(PlaylistIcon), findsOneWidget);
        final indicator = find.byKey(
          const ValueKey('desktop_navigation_indicator'),
        );
        RRect indicatorShape() {
          final paint = tester.widget<CustomPaint>(
            find
                .descendant(of: indicator, matching: find.byType(CustomPaint))
                .first,
          );
          final canvas = TestRecordingCanvas();
          paint.painter!.paint(canvas, tester.getSize(indicator));
          return canvas.invocations
                  .singleWhere(
                    (call) => call.invocation.memberName == #drawRRect,
                  )
                  .invocation
                  .positionalArguments
                  .first
              as RRect;
        }

        double iconCenter(int index) =>
            tester
                .getCenter(find.byKey(iconKeys[destinations[index].type.index]))
                .dy -
            tester.getTopLeft(indicator).dy;
        final unselectedPlaylistIcon = tester.widget<PlaylistIcon>(
          find.byType(PlaylistIcon),
        );
        expect(unselectedPlaylistIcon.filled, isFalse);
        final isWindowsPlatform =
            Theme.of(tester.element(find.byType(PlaylistIcon))).platform ==
            TargetPlatform.windows;
        expect(
          unselectedPlaylistIcon.size,
          closeTo(isWindowsPlatform ? 22 : 21, 0.001),
        );
        for (var state = 0; state < 2; state++) {
          final bounds = tester.getRect(find.byType(DesktopMainNavigation));
          final point = bounds.bottomLeft + const Offset(1, -1);
          final previousEvents = backgroundEvents;
          await tester.tapAt(point);
          await tester.longPressAt(point);
          await tester.tapAt(point, buttons: kSecondaryMouseButton);
          await tester.dragFrom(point, const Offset(0, -80));
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: point,
              scrollDelta: const Offset(0, 60),
            ),
          );
          expect(backgroundEvents, previousEvents);
          await tester.tapAt(Offset(bounds.right + 1, bounds.center.dy));
          expect(backgroundEvents, previousEvents + 1);
          final previousCenter = indicatorShape().outerRect.center.dy;
          await tester.tapAt(
            tester.getCenter(
              find.byKey(iconKeys[destinations[state + 1].type.index]),
            ),
          );
          await tester.pump();
          expect(
            indicatorShape().outerRect.center.dy,
            closeTo(previousCenter, 0.01),
          );
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            indicatorShape().outerRect.center.dy,
            inExclusiveRange(previousCenter, iconCenter(state + 1)),
          );
          await tester.pump(const Duration(milliseconds: 160));
          expect(
            indicatorShape().outerRect.center.dy,
            closeTo(iconCenter(state + 1), 0.01),
          );
          await tester.pumpAndSettle();
          expect(activePage.value, state + 1);
          if (!collapsed) {
            await tester.tap(find.byIcon(Icons.menu_open_rounded));
            await tester.pumpAndSettle();
          }
        }
        final selectedPlaylistIcon = tester.widget<PlaylistIcon>(
          find.byType(PlaylistIcon),
        );
        expect(selectedPlaylistIcon.filled, isTrue);
        expect(selectedPlaylistIcon.size, closeTo(22, 0.001));
        activePage.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final reversingAt = indicatorShape().outerRect.center.dy;
        activePage.value = 1;
        await tester.pump();
        expect(
          indicatorShape().outerRect.center.dy,
          closeTo(reversingAt, 0.01),
        );
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          indicatorShape().outerRect.center.dy,
          closeTo(iconCenter(1), 0.01),
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await tester.pump();
        activePage.value = 0;
        await tester.pump();
        expect(
          indicatorShape().outerRect.center.dy,
          closeTo(iconCenter(0), 0.01),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'landscape rail motion synchronizes ${platform.name} sidebar and content widths',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await AppPreferences.init();
        final i18n = AppLanguageProvider();
        final activePage = ValueNotifier(0);
        final iconKeys = List.generate(
          MainDestinationType.values.length,
          (_) => GlobalKey(),
        );
        final iconLinks = List.generate(
          MainDestinationType.values.length,
          (_) => LayerLink(),
        );
        final destinations = resolveMainDestinations(
          showLocalLibrary: true,
          showAsmrOne: true,
        );
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          i18n.dispose();
          activePage.dispose();
        });
        var collapsed = false;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: Row(
                  children: [
                    RepaintBoundary(
                      key: const ValueKey('sidebar_capture'),
                      child: DesktopMainNavigation(
                        i18n: i18n,
                        overlaySessions: const [],
                        destinations: destinations,
                        isMenuCollapsed: collapsed,
                        activePageIndex: activePage,
                        menuIconKeys: iconKeys,
                        menuIconLinks: iconLinks,
                        collapseOffset: (_, _) => Offset.zero,
                        onSwitchPage: (index) => activePage.value = index,
                        onToggleMenu: () => setState(() {
                          collapsed = !collapsed;
                        }),
                        playbackGeometryKey: GlobalKey(),
                        onReportPlaybackRect:
                            ({
                              required dockCollapsed,
                              required dockAreaWidth,
                              required expandedDockWidth,
                            }) {},
                      ),
                    ),
                    const Expanded(
                      child: ColoredBox(
                        key: ValueKey('content'),
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final target = find.byKey(iconKeys[MainDestinationType.library.index]);
        final toggle = find.widgetWithIcon(IconButton, Icons.menu_open_rounded);
        if (platform == TargetPlatform.windows) {
          expect(tester.getSize(target), const Size(48, 40));
          expect(
            tester.getSize(find.byType(DesktopMainNavigation)).width,
            DesktopMainNavigation.windowsExpandedWidth,
          );
        } else {
          expect(tester.getSize(target), tester.getSize(toggle));
          expect(
            tester.getSize(find.byType(DesktopMainNavigation)).width,
            DesktopMainNavigation.landscapeExpandedWidth,
          );
        }
        Future<void> expectSidebarBackgroundAtEdges() async {
          final colors = (await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('sidebar_capture')),
            );
            final image = await boundary.toImage();
            final bytes = (await image.toByteData())!;
            Color pixel(int x, int y) {
              final offset = (y * image.width + x) * 4;
              return Color.fromARGB(
                bytes.getUint8(offset + 3),
                bytes.getUint8(offset),
                bytes.getUint8(offset + 1),
                bytes.getUint8(offset + 2),
              );
            }

            final result = [
              pixel(2, 2),
              pixel(image.width - 3, 2),
              pixel(2, image.height - 3),
              pixel(image.width - 3, image.height - 3),
              pixel(image.width ~/ 2, 0),
              pixel(image.width ~/ 2, image.height - 1),
              pixel(0, image.height ~/ 2),
              pixel(image.width - 1, image.height ~/ 2),
            ];
            image.dispose();
            return result;
          }))!;
          final theme = Theme.of(tester.element(target));
          final background = theme.colorScheme.surfaceContainerLow;
          expect(colors, everyElement(background));
        }

        await expectSidebarBackgroundAtEdges();
        final center = tester.getCenter(target);
        final railBounds = tester.getRect(find.byType(NavigationRail));
        final capsule = Rect.fromLTRB(
          center.dx - 24,
          center.dy - 24,
          railBounds.right - 8,
          center.dy + 24,
        );
        final samples = [
          Offset(capsule.left + 8, capsule.center.dy),
          Offset(capsule.right - 12, capsule.center.dy + 15),
          capsule.topLeft + const Offset(2, 2),
          capsule.topRight + const Offset(-2, 2),
        ];
        Future<List<int>> capsulePixels() async =>
            (await tester.runAsync(() async {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(const ValueKey('sidebar_capture')),
              );
              final image = await boundary.toImage();
              final data = (await image.toByteData())!;
              final pixels = samples.map((point) {
                final local = boundary.globalToLocal(point);
                return data.getUint32(
                  (local.dy.floor() * image.width + local.dx.floor()) * 4,
                );
              }).toList();
              image.dispose();
              return pixels;
            }))!;
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: const Offset(1000, 400));
        await tester.pumpAndSettle();
        final idlePixels = await capsulePixels();
        final targetIcon = find.byKey(
          const ValueKey<String>('main_destination_music_library'),
        );
        double iconScale() => tester
            .widgetList<Transform>(
              find.ancestor(of: targetIcon, matching: find.byType(Transform)),
            )
            .where((transform) => !transform.transformHitTests)
            .fold<double>(1.0, (scale, t) => scale * t.transform.entry(0, 0));

        final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
        final labelFinder = find.byWidget(rail.destinations[1].label);
        Color? labelColor() => tester
            .widget<RichText>(
              find.descendant(of: labelFinder, matching: find.byType(RichText)),
            )
            .text
            .style
            ?.color;
        final idleLabelColor = labelColor();
        final labelRect = tester.getRect(labelFinder);
        double labelScale() {
          final glyph = find.descendant(
            of: labelFinder,
            matching: find.byType(RichText),
          );
          final scales = tester
              .widgetList<Transform>(
                find.ancestor(of: glyph, matching: find.byType(Transform)),
              )
              .where((transform) => !transform.transformHitTests);
          return scales.isEmpty ? 1.0 : scales.first.transform.entry(0, 0);
        }
        final primary = Theme.of(
          tester.element(find.byType(DesktopMainNavigation)),
        ).colorScheme.primary;
        expect(idleLabelColor, isNot(primary));
        await mouse.moveTo(tester.getCenter(labelFinder));
        await tester.pumpAndSettle();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );
        expect(labelColor(), primary);
        expect(labelScale(), 1.0);
        expect(tester.getRect(labelFinder), labelRect);
        expect(activePage.value, 0);
        final labelHover = await capsulePixels();
        if (platform == TargetPlatform.windows) {
          expect(labelHover.take(2), isNot(equals(idlePixels.take(2))));
          expect(labelHover.skip(2), idlePixels.skip(2));
        } else {
          expect(labelHover, idlePixels);
        }
        expect(iconScale(), 1.0);
        await mouse.down(
          tester.getCenter(find.byWidget(rail.destinations[1].label)),
        );
        await tester.pumpAndSettle();
        final labelPress = await capsulePixels();
        if (platform == TargetPlatform.windows) {
          expect(labelPress.take(2), isNot(equals(idlePixels.take(2))));
          expect(labelPress.skip(2), idlePixels.skip(2));
        } else {
          expect(labelPress, idlePixels);
        }
        expect(iconScale(), 1.0);
        expect(labelColor(), primary);
        expect(labelScale(), 1.0);
        expect(activePage.value, 0);
        await mouse.cancel();
        await tester.pumpAndSettle();
        await mouse.moveTo(center);
        await tester.pumpAndSettle();
        expect(labelColor(), primary);
        expect(labelScale(), 1.0);
        final iconHover = await capsulePixels();
        expect(iconHover, labelHover);
        expect(iconScale(), 1.0);
        await mouse.down(center);
        await tester.pumpAndSettle();
        final iconPress = await capsulePixels();
        expect(iconPress, labelPress);
        expect(iconScale(), 1.0);
        await mouse.cancel();
        await tester.pumpAndSettle();
        await mouse.moveTo(center + const Offset(25, 0));
        await tester.pumpAndSettle();
        expect(await capsulePixels(), labelHover);
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.click,
        );
        await mouse.moveTo(samples[2]);
        await tester.pumpAndSettle();
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );
        expect(labelColor(), idleLabelColor);
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(await capsulePixels(), idlePixels);
        expect(labelColor(), idleLabelColor);
        expect(labelScale(), 1.0);
        for (final point in [
          center + const Offset(-25, 0),
          center + const Offset(0, 25),
          center + const Offset(0, -25),
          ...samples.skip(2),
        ]) {
          await tester.tapAt(point);
          await tester.pumpAndSettle();
          expect(activePage.value, 0, reason: 'outside the capsule at $point');
        }
        for (final point in [
          center,
          center + const Offset(25, 0),
          tester.getCenter(labelFinder),
          Offset(capsule.right - 4, center.dy),
        ]) {
          await tester.tapAt(point);
          await tester.pumpAndSettle();
          expect(activePage.value, 1, reason: 'inside the capsule at $point');
          activePage.value = 0;
          await tester.pumpAndSettle();
        }
        await tester.tapAt(center);
        await tester.pumpAndSettle();
        final selectedPixels = await capsulePixels();
        expect(selectedPixels.take(2), isNot(idlePixels.take(2)));
        expect(selectedPixels.skip(2), idlePixels.skip(2));

        final toggleCenter = tester.getCenter(toggle);
        final destinationIcons = destinations
            .map(
              (destination) => find.byKey(
                ValueKey<String>(
                  'main_destination_${destination.labelKey}',
                ),
              ),
            )
            .toList();
        final iconCenters = destinationIcons.map(tester.getCenter).toList();
        final selectedIndicator = find.byKey(
          const ValueKey('desktop_navigation_indicator'),
        );
        Rect selectedShape() {
          final paint = tester.widget<CustomPaint>(
            find
                .descendant(
                  of: selectedIndicator,
                  matching: find.byType(CustomPaint),
                )
                .first,
          );
          final canvas = TestRecordingCanvas();
          paint.painter!.paint(canvas, tester.getSize(selectedIndicator));
          final shape =
              canvas.invocations
                      .singleWhere(
                        (call) => call.invocation.memberName == #drawRRect,
                      )
                      .invocation
                      .positionalArguments
                      .first
                  as RRect;
          return shape.outerRect.shift(tester.getTopLeft(selectedIndicator));
        }

        final isWindows = platform == TargetPlatform.windows;
        final expandedWidth = isWindows ? 224.0 : 260.0;
        final expandedIndicatorWidth = expandedWidth - 32;
        final indicatorHeight = isWindows ? 40.0 : 48.0;
        final expandedContentWidth = 1280.0 - expandedWidth;
        for (final icon in [Icons.menu_open_rounded, Icons.menu_rounded]) {
          await tester.tap(find.byIcon(icon));
          await tester.pump();
          expect(destinationIcons.map(tester.getCenter), iconCenters);
          expect(
            selectedShape().width,
            collapsed ? expandedIndicatorWidth : 48,
          );
          final initialSidebarRect = tester.getRect(
            find.byType(DesktopMainNavigation),
          );
          final initialContentRect = tester.getRect(
            find.byKey(const ValueKey('content')),
          );
          expect(
            initialSidebarRect.width,
            closeTo(collapsed ? expandedWidth : 80, 0.01),
          );
          expect(initialContentRect.left, closeTo(initialSidebarRect.right, 0.01));
          expect(
            initialContentRect.width,
            closeTo(collapsed ? expandedContentWidth : 1200, 0.01),
          );
          expect(UiInteractionCoordinator.instance.isInteracting, isTrue);
          var previousWidth = selectedShape().width;
          var previousContentWidth = initialContentRect.width;
          for (final step in [1, 15, 25, 25, 25, 25, 25]) {
            await tester.pump(Duration(milliseconds: step));
            expect(destinationIcons.map(tester.getCenter), iconCenters);
            final indicator = selectedShape();
            final sidebarRect = tester.getRect(
              find.byType(DesktopMainNavigation),
            );
            final contentRect = tester.getRect(
              find.byKey(const ValueKey('content')),
            );
            expect(indicator.left, center.dx - 24);
            expect(indicator.height, indicatorHeight);
            expect(
              indicator.width,
              collapsed ? lessThan(previousWidth) : greaterThan(previousWidth),
            );
            expect(sidebarRect.width, closeTo(indicator.width + 32, 0.01));
            expect(contentRect.left, closeTo(sidebarRect.right, 0.01));
            expect(
              contentRect.width,
              closeTo(1280 - sidebarRect.width, 0.01),
            );
            expect(
              contentRect.width,
              collapsed
                  ? greaterThan(previousContentWidth)
                  : lessThan(previousContentWidth),
            );
            previousWidth = indicator.width;
            previousContentWidth = contentRect.width;
            expect(
              tester.getCenter(
                find.widgetWithIcon(
                  IconButton,
                  collapsed ? Icons.menu_rounded : Icons.menu_open_rounded,
                ),
              ),
              toggleCenter,
            );
          }
          await tester.pumpAndSettle();
          expect(
            selectedShape().size,
            Size(collapsed ? 48 : expandedIndicatorWidth, indicatorHeight),
          );
          expect(
            tester.getSize(find.byType(DesktopMainNavigation)).width,
            closeTo(collapsed ? 80 : expandedWidth, 0.01),
          );
          expect(
            tester.getSize(find.byKey(const ValueKey('content'))).width,
            closeTo(collapsed ? 1200 : expandedContentWidth, 0.01),
          );
          await expectSidebarBackgroundAtEdges();
          final otherTarget = find.byKey(
            iconKeys[MainDestinationType.settings.index],
          );
          final otherCenter = tester.getCenter(otherTarget);
          for (final offset in [
            if (collapsed) const Offset(25, 0),
            const Offset(-25, 0),
            const Offset(0, 25),
            const Offset(0, -25),
          ]) {
            await tester.tapAt(otherCenter + offset);
            await tester.pumpAndSettle();
            expect(activePage.value, 1);
          }
          if (!collapsed) {
            final rail = tester.widget<NavigationRail>(
              find.byType(NavigationRail),
            );
            await tester.tap(find.byWidget(rail.destinations.last.label));
            await tester.pumpAndSettle();
            expect(activePage.value, destinations.length - 1);
            activePage.value = 1;
            await tester.pumpAndSettle();
          }
          final nextToggle = find.widgetWithIcon(
            IconButton,
            collapsed ? Icons.menu_rounded : Icons.menu_open_rounded,
          );
          expect(destinationIcons.map(tester.getCenter), iconCenters);
          expect(tester.getCenter(nextToggle), toggleCenter);
          expect(
            tester.getSize(target),
            Size(tester.getSize(nextToggle).width, indicatorHeight),
          );
          expect(tester.takeException(), isNull);
        }
        tester.view.physicalSize = const Size(1280, 320);
        await tester.pumpAndSettle();
        final railScroll = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(NavigationRail),
            matching: find.byType(Scrollable),
          ),
        );
        expect(railScroll.position.maxScrollExtent, greaterThan(0));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(target) + const Offset(25, 0),
            scrollDelta: const Offset(0, 60),
          ),
        );
        await tester.pumpAndSettle();
        expect(railScroll.position.pixels, greaterThan(0));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'Windows desktop navigation provides collapsed tooltips without a shortcuts button',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final i18n = AppLanguageProvider();
      final activePage = ValueNotifier(0);
      final iconKeys = List.generate(
        MainDestinationType.values.length,
        (_) => GlobalKey(),
      );
      final destinations = resolveMainDestinations(
        showLocalLibrary: true,
        showAsmrOne: true,
      );
      addTearDown(() {
        i18n.dispose();
        activePage.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopMainNavigation(
              i18n: i18n,
              overlaySessions: const [],
              destinations: destinations,
              isMenuCollapsed: true,
              activePageIndex: activePage,
              menuIconKeys: iconKeys,
              menuIconLinks: List.generate(
                MainDestinationType.values.length,
                (_) => LayerLink(),
              ),
              collapseOffset: (_, _) => Offset.zero,
              onSwitchPage: (index) => activePage.value = index,
              onToggleMenu: () {},
              playbackGeometryKey: GlobalKey(),
              onReportPlaybackRect:
                  ({
                    required dockCollapsed,
                    required dockAreaWidth,
                    required expandedDockWidth,
                  }) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Collapsed destination icon buttons carry localized tooltips.
      for (final destination in destinations) {
        expect(find.byTooltip(i18n.tr(destination.labelKey)), findsOneWidget);
      }

      expect(find.byIcon(Icons.keyboard_rounded), findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows navigation rail clears highlight after clicking and switching tabs',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final i18n = AppLanguageProvider();
      final activePage = ValueNotifier(1);
      final iconKeys = List.generate(
        MainDestinationType.values.length,
        (_) => GlobalKey(),
      );
      final destinations = resolveMainDestinations(
        showLocalLibrary: true,
        showAsmrOne: true,
      );
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        i18n.dispose();
        activePage.dispose();
      });

      var collapsed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: DesktopMainNavigation(
                i18n: i18n,
                overlaySessions: const [],
                destinations: destinations,
                isMenuCollapsed: collapsed,
                activePageIndex: activePage,
                menuIconKeys: iconKeys,
                menuIconLinks: List.generate(
                  MainDestinationType.values.length,
                  (_) => LayerLink(),
                ),
                collapseOffset: (_, _) => Offset.zero,
                onSwitchPage: (index) => activePage.value = index,
                onToggleMenu: () => setState(() => collapsed = !collapsed),
                playbackGeometryKey: GlobalKey(),
                onReportPlaybackRect:
                    ({
                      required dockCollapsed,
                      required dockAreaWidth,
                      required expandedDockWidth,
                    }) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Color playlistColor() {
        final paint = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(PlaylistIcon),
            matching: find.byType(CustomPaint),
          ),
        );
        return (paint.painter! as PlaylistIconPainter).color;
      }

      Element playlistIconButtonElement() => tester.element(
        find.ancestor(
          of: find.byType(PlaylistIcon),
          matching: find.byType(IconButton),
        ),
      );

      final cs = Theme.of(
        tester.element(find.byType(DesktopMainNavigation)),
      ).colorScheme;
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      final playlistLabelCenter = tester.getCenter(
        find.byWidget(rail.destinations[2].label),
      );
      final libraryCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('main_destination_music_library')),
      );
      final playlistCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('main_destination_nav_sessions')),
      );

      expect(playlistColor(), cs.onSurfaceVariant);

      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(600, 400));
      await tester.pumpAndSettle();

      // Hover expanded label, click it, then collapse the rail and switch back.
      final initialElement = playlistIconButtonElement();
      await mouse.moveTo(playlistLabelCenter);
      await tester.pumpAndSettle();
      expect(playlistColor(), cs.primary);

      await mouse.down(playlistLabelCenter);
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(activePage.value, 2);
      expect(playlistIconButtonElement(), same(initialElement));

      await tester.tap(find.byIcon(Icons.menu_open_rounded));
      await tester.pumpAndSettle();
      await mouse.moveTo(libraryCenter);
      await tester.pumpAndSettle();
      await mouse.down(libraryCenter);
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(activePage.value, 1);
      expect(playlistColor(), cs.onSurfaceVariant);

      // Collapsed: hover playlist icon, click it, switch to library, move away.
      await mouse.moveTo(playlistCenter);
      await tester.pumpAndSettle();
      expect(playlistColor(), cs.primary);

      await mouse.down(playlistCenter);
      await tester.pump();
      await mouse.up();
      await tester.pump();
      expect(activePage.value, 2);
      expect(playlistIconButtonElement(), same(initialElement));

      await mouse.moveTo(libraryCenter);
      await tester.pumpAndSettle();
      await mouse.down(libraryCenter);
      await tester.pump();
      await mouse.up();
      await mouse.moveTo(const Offset(600, 400));
      await tester.pumpAndSettle();
      expect(activePage.value, 1);
      expect(playlistColor(), cs.onSurfaceVariant);

      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows expanded disabled floating player button explains no active session via Tooltip',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final i18n = AppLanguageProvider();
      final activePage = ValueNotifier(0);
      final iconKeys = List.generate(
        MainDestinationType.values.length,
        (_) => GlobalKey(),
      );
      final destinations = resolveMainDestinations(
        showLocalLibrary: true,
        showAsmrOne: true,
      );
      addTearDown(() {
        i18n.dispose();
        activePage.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: DesktopMainNavigation(
              i18n: i18n,
              overlaySessions: const [],
              destinations: destinations,
              isMenuCollapsed: false,
              activePageIndex: activePage,
              menuIconKeys: iconKeys,
              menuIconLinks: List.generate(
                MainDestinationType.values.length,
                (_) => LayerLink(),
              ),
              collapseOffset: (_, _) => Offset.zero,
              onSwitchPage: (index) => activePage.value = index,
              onToggleMenu: () {},
              playbackGeometryKey: GlobalKey(),
              onReportPlaybackRect:
                  ({
                    required dockCollapsed,
                    required dockAreaWidth,
                    required expandedDockWidth,
                  }) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byTooltip(i18n.tr('floating_player_no_session')),
        findsOneWidget,
      );
    },
    variant: kWindowsPlatform,
  );
}
