import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/presentation/routed_playback_dock_host.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_actions.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:doujin_audio/features/player/presentation/playlist_view_models.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_route.dart';
import 'support/app_runtime_test_fixture.dart';
import 'support/runtime_test_models.dart';

final _dock = find.byKey(
  const ValueKey<String>('routed_playback_dock'),
  skipOffstage: false,
);
final _content = find.descendant(
  of: _dock,
  matching: find.byType(ActiveSessionCarousel, skipOffstage: false),
);

class _MenuSessionDetailRoute extends SessionDetailRoute {
  _MenuSessionDetailRoute() : super(sessionId: 'dock_session');

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => const Scaffold(body: Text('Playback'));
}

Future<GlobalKey<NavigatorState>> _pumpHost(
  WidgetTester tester,
  TargetPlatform platform, {
  bool reducedMotion = false,
  bool dockCollapsed = true,
  bool? showAsmrOne,
  Size? viewportSize,
  EdgeInsets padding = EdgeInsets.zero,
  Widget? home,
  ValueNotifier<int>? navigatorRevision,
  PlaybackDockGeometryController? geometryController,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  final size =
      viewportSize ??
      (platform == TargetPlatform.windows
          ? const Size(1280, 800)
          : const Size(390, 820));
  tester.view.physicalSize = size;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
  final fixture = AppRuntimeWidgetTestFixture(
    configureSettingsRepository: (settings) {
      if (showAsmrOne == null) return;
      settings.showAsmrOne = showAsmrOne;
      settings.showLocalLibrary = true;
      settings.showMyPage = true;
    },
  );
  addTearDown(fixture.dispose);
  final session = PlaybackSession(
    id: 'dock_session',
    currentTrackPath: '/audio/dock.mp3',
    loopMode: SessionLoopMode.single,
    nonSingleLoopMode: SessionLoopMode.single,
    volume: 1,
    createdAt: DateTime(2026),
    state: const PlayerState(true, ProcessingState.ready),
  );
  addTearDown(session.shutdown);
  fixture.playbackService.registerSession(session);
  final navigator = GlobalKey<NavigatorState>();
  final interactionObserver = UiInteractionNavigatorObserver();
  addTearDown(interactionObserver.resetForTest);
  await tester.pumpWidget(
    fixture.build(
      RoutedPlaybackDockHost(
        navigatorKey: navigator,
        geometry: geometryController,
        builder: (context, observer, geometry, wrapNavigator) {
          final right = platform == TargetPlatform.windows ? 556.0 : 374.0;
          final top = size.height - 68;
          final dockWidth = dockCollapsed ? 56.0 : 244.0;
          geometry.updateMainGeometry(
            coverRect: Rect.fromLTWH(right - dockWidth + 4, top + 4, 48, 48),
            dockRect: Rect.fromLTWH(right - dockWidth, top, dockWidth, 56),
            expandedDockRect: Rect.fromLTWH(right - 244, top, 244, 56),
            dockCollapsed: dockCollapsed,
          );
          return MaterialApp(
            navigatorKey: navigatorRevision == null ? navigator : null,
            navigatorObservers: navigatorRevision == null
                ? [observer, interactionObserver]
                : [],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(disableAnimations: reducedMotion, padding: padding),
              child: Builder(
                builder: (context) => wrapNavigator(context, child!),
              ),
            ),
            home: navigatorRevision == null
                ? home ?? const Scaffold(body: Text('Home'))
                : ValueListenableBuilder<int>(
                    valueListenable: navigatorRevision,
                    builder: (_, _, _) => Navigator(
                      key: navigator,
                      observers: [observer, interactionObserver],
                      pages: [
                        MaterialPage<void>(
                          child: home ?? const Scaffold(body: Text('Home')),
                        ),
                      ],
                      onDidRemovePage: (_) {},
                    ),
                  ),
          );
        },
      ),
      overrides: [
        mainOverlayUiProvider.overrideWithValue(
          MainOverlayUiState(
            overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
            playingSessionCount: 1,
            hasPlayingAudioSession: true,
            activeSessionCount: 1,
            isInitialized: true,
            startupReady: true,
          ),
        ),
      ],
    ),
  );
  await tester.pumpAndSettle();
  return navigator;
}

PageRoute<void> _detailRoute(
  GlobalKey<NavigatorState> navigator, {
  Widget? child,
}) => buildAppPageRoute<void>(
  context: navigator.currentContext!,
  settings: const RouteSettings(name: workDetailRouteName),
  child: child ?? const Scaffold(body: Text('Detail')),
);

Future<void> _exercisePointerInputs(
  WidgetTester tester,
  Offset point, {
  Route<void>? detailRoute,
}) async {
  for (final input in <Future<void> Function()>[
    () => tester.tapAt(point),
    () => tester.longPressAt(point),
    () => tester.tapAt(point, buttons: kSecondaryMouseButton),
    () => tester.dragFrom(point, const Offset(0, -80)),
    () => tester.sendEventToBinding(
      PointerScrollEvent(position: point, scrollDelta: const Offset(0, 60)),
    ),
  ]) {
    await input();
    if (detailRoute != null) {
      await tester.pumpAndSettle();
      if (!detailRoute.isCurrent) {
        // Landscape playback can defer its pop until portrait restoration
        // finishes or times out. Advance the clock before the next gesture.
        detailRoute.navigator!.pop();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(detailRoute.isCurrent, isTrue);
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(
      notificationsChannel,
      (_) async => <String, Object?>{'ok': true, 'value': null},
    );
    SharedPreferences.setMockInitialValues({});
    UiInteractionCoordinator.instance.resetForTest();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(notificationsChannel, null);
    UiInteractionCoordinator.instance.resetForTest();
  });

  for (final (width, showAsmr, expectedWidth) in [
    (350.0, true, 342.0),
    (350.0, false, 326.0 * 0.96),
    (360.0, true, 336.0 * 0.96),
  ]) {
    testWidgets('portrait dock at $width with ASMR enabled = $showAsmr', (
      tester,
    ) async {
      final navigator = await _pumpHost(
        tester,
        TargetPlatform.android,
        viewportSize: Size(width, 820),
        showAsmrOne: showAsmr,
      );
      unawaited(navigator.currentState!.push(_detailRoute(navigator)));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(_dock);
      expect(bounds.width, closeTo(expectedWidth, 0.01));
      expect(bounds.center.dx, closeTo(width / 2, 0.01));
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('returning during a dock replacement starts at its visible size', (
    tester,
  ) async {
    final navigator = await _pumpHost(tester, TargetPlatform.android);
    unawaited(navigator.currentState!.push(_detailRoute(navigator)));
    await tester.pumpAndSettle();
    final bounds = tester.getRect(_dock);
    final carousel = tester.state(_content);
    final search = buildAppSearchPageRoute(
      context: navigator.currentContext!,
      child: const Scaffold(body: Text('Search')),
    );
    unawaited(
      navigator.currentState!.pushAndRemoveUntil(
        search,
        (route) => route.isFirst,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(search.animation!.value, inExclusiveRange(0, 1));
    expect(tester.getRect(_dock), bounds);
    expect(tester.state(_content), same(carousel));

    navigator.currentState!.pop();
    await tester.pump();
    expect(tester.getRect(_dock), bounds);
    await tester.pump(const Duration(milliseconds: 24));
    expect(tester.getRect(_dock).width, lessThan(bounds.width));
    await tester.pumpAndSettle();
    expect(_dock, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('portrait dock blocks its full bottom strip and releases it', (
    tester,
  ) async {
    var backgroundEvents = 0;
    Widget background(String label) => Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => backgroundEvents++,
      onPointerMove: (_) => backgroundEvents++,
      onPointerSignal: (_) => backgroundEvents++,
      child: SizedBox.expand(child: Text(label)),
    );
    final navigator = await _pumpHost(
      tester,
      TargetPlatform.android,
      padding: const EdgeInsets.only(bottom: 30),
      home: Scaffold(body: background('Home')),
    );
    unawaited(
      navigator.currentState!.push(
        _detailRoute(navigator, child: Scaffold(body: background('Detail'))),
      ),
    );
    await tester.pumpAndSettle();
    for (final point in [
      const Offset(1, 735),
      const Offset(389, 735),
      const Offset(195, 819),
    ]) {
      await _exercisePointerInputs(tester, point);
      expect(
        backgroundEvents,
        0,
        reason: 'The whole dock strip blocks $point.',
      );
    }
    await tester.tapAt(const Offset(1, 733));
    expect(backgroundEvents, 1);

    var dialogTaps = 0;
    unawaited(
      showDialog<void>(
        context: navigator.currentContext!,
        useRootNavigator: false,
        builder: (_) => Align(
          alignment: Alignment.bottomCenter,
          child: GestureDetector(
            key: const ValueKey('dock_overlay_dialog'),
            onTap: () => dialogTaps++,
            child: const SizedBox(
              width: 100,
              height: 100,
              child: ColoredBox(color: Colors.white),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final dialog = find.byKey(const ValueKey('dock_overlay_dialog'));
    final dialogCenter = tester.getCenter(dialog);
    expect(dialogCenter.dy, greaterThanOrEqualTo(734));
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.ancestor(of: dialog, matching: find.byType(RepaintBoundary)).last,
      );
      final image = await boundary.toImage();
      addTearDown(() => image.dispose());
      final pixels = (await image.toByteData())!;
      final local = boundary.globalToLocal(dialogCenter);
      final offset = (local.dy.floor() * image.width + local.dx.floor()) * 4;
      expect(
        pixels.getUint32(offset),
        0xffffffff,
        reason: 'The white dialog must paint over the dock at its center.',
      );
    });
    await tester.tap(dialog);
    expect(dialogTaps, 1);
    expect(backgroundEvents, 1);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1, 819));
    expect(backgroundEvents, 1);

    final removedDialog = DialogRoute<void>(
      context: navigator.currentContext!,
      builder: (_) => const AlertDialog(content: Text('Removed popup')),
    );
    unawaited(navigator.currentState!.push(removedDialog));
    await tester.pumpAndSettle();
    navigator.currentState!.removeRoute(removedDialog);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1, 819));
    expect(backgroundEvents, 1);

    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(body: background('Covered')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1, 819));
    expect(backgroundEvents, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1, 819));
    expect(backgroundEvents, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1, 819));
    expect(backgroundEvents, 3);
    expect(_dock, findsNothing);
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'work header fades beneath playback detail and restores on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        const headerKey = ValueKey('covered_work_header');
        const bodyKey = ValueKey('covered_work_body');
        unawaited(
          navigator.currentState!.push(
            _detailRoute(
              navigator,
              child: const Scaffold(
                body: Column(
                  children: [
                    AppPageHeaderTransition(
                      child: SizedBox(
                        key: headerKey,
                        height: 60,
                        width: double.infinity,
                        child: ColoredBox(color: Colors.red),
                      ),
                    ),
                    Expanded(
                      child: AppPageContentTransition(
                        child: SizedBox.expand(key: bodyKey),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final header = find.byKey(headerKey, skipOffstage: false);
        final body = find.byKey(bodyKey, skipOffstage: false);
        final bodyRect = tester.getRect(body);
        double headerOpacity() => tester
            .widget<FadeTransition>(
              find.ancestor(
                of: header,
                matching: find.byWidgetPredicate(
                  (widget) => widget is FadeTransition,
                  skipOffstage: false,
                ),
              ).first,
            )
            .opacity
            .value;
        expect(headerOpacity(), 1);
        final playback = buildSessionDetailRoute(sessionId: 'dock_session');
        unawaited(navigator.currentState!.push(playback));
        await tester.pumpAndSettle();
        expect(headerOpacity(), 0);
        expect(tester.getRect(body), bodyRect);
        await tester.tap(
          find.byKey(const ValueKey('session_detail_close_button')),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(headerOpacity(), inExclusiveRange(0, 1));
        expect(tester.getRect(body), bodyRect);
        await tester.pumpAndSettle();
        expect(headerOpacity(), 1);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'pages cover the retained dock throughout entry and exit on $platform',
      (tester) async {
        final revision = ValueNotifier(0);
        addTearDown(revision.dispose);
        final navigator = await _pumpHost(
          tester,
          platform,
          navigatorRevision: revision,
        );
        final page = find.byKey(
          const ValueKey('covering_page'),
          skipOffstage: false,
        );
        unawaited(
          navigator.currentState!.push(
            _detailRoute(
              navigator,
              child: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      buildAppPageRoute<void>(
                        context: context,
                        child: const ColoredBox(
                          key: ValueKey('covering_page'),
                          color: Colors.white,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                    child: const Text('Open page'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        final contentState = tester.state(_content);
        final point = tester.getRect(_dock).centerRight - const Offset(8, 0);
        await tester.tap(find.text('Open page'));
        revision.value++;
        Future<bool> expectCoveredPixel(String phase, int frame) async {
          final route = ModalRoute.of(tester.element(page))!;
          if (route.offstage || route.animation!.value == 0) return false;
          if (!tester.getRect(page).contains(point)) return false;
          final pixel = await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find
                  .ancestor(of: page, matching: find.byType(RepaintBoundary))
                  .last,
            );
            final image = await boundary.toImage();
            addTearDown(() => image.dispose());
            final pixels = (await image.toByteData())!;
            final local = boundary.globalToLocal(point);
            final offset =
                (local.dy.floor() * image.width + local.dx.floor()) * 4;
            return pixels.getUint32(offset);
          });
          expect(
            pixel,
            0xffffffff,
            reason: 'The $phase page must cover the dock on frame $frame.',
          );
          expect(tester.state(_content), same(contentState));
          return true;
        }

        var coveredFrames = 0;
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (await expectCoveredPixel('entering', frame)) coveredFrames++;
        }
        expect(coveredFrames, greaterThan(2));
        navigator.currentState!.pop();
        revision.value++;
        coveredFrames = 0;
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 8));
          if (page.evaluate().isEmpty) break;
          if (await expectCoveredPixel('exiting', frame)) coveredFrames++;
        }
        expect(coveredFrames, greaterThan(2));
        await tester.pumpAndSettle();
        expect(_dock.hitTestable(), findsOneWidget);
        expect(tester.state(_content), same(contentState));
        navigator.currentState!.pop();
        await pumpAndSettleWithAsync(tester);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets('landscape dock blocks its rectangle only on $platform', (
      tester,
    ) async {
      var backgroundEvents = 0;
      final navigator = await _pumpHost(
        tester,
        platform,
        viewportSize: const Size(1280, 800),
      );
      final detail = _detailRoute(
        navigator,
        child: Scaffold(
          body: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => backgroundEvents++,
            onPointerMove: (_) => backgroundEvents++,
            onPointerSignal: (_) => backgroundEvents++,
            child: const SizedBox.expand(),
          ),
        ),
      );
      unawaited(navigator.currentState!.push(detail));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(_dock);
      await _exercisePointerInputs(
        tester,
        bounds.topLeft + const Offset(1, 1),
        detailRoute: detail,
      );
      expect(backgroundEvents, 0);
      await tester.tapAt(bounds.topLeft - const Offset(1, 0));
      await tester.tapAt(Offset(bounds.right + 1, bounds.center.dy));
      await tester.tapAt(Offset(bounds.center.dx, bounds.bottom + 1));
      expect(backgroundEvents, 3);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.pump(UiInteractionCoordinator.instance.idleDelay);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
      'page opened from playback menu stays above it after a dialog on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        void expectRetainedDock() {
          expect(_dock, findsOneWidget);
          expect(_dock.hitTestable(), findsNothing);
          expect(
            find.ancestor(
              of: _dock,
              matching: find.byType(AnimatedOpacity, skipOffstage: false),
            ),
            findsNothing,
          );
        }

        unawaited(navigator.currentState!.push(_detailRoute(navigator)));
        await tester.pumpAndSettle();
        expect(_dock.hitTestable(), findsOneWidget);
        unawaited(navigator.currentState!.push(_MenuSessionDetailRoute()));
        await tester.pumpAndSettle();
        unawaited(
          AppBottomSheet.show<void>(
            context: navigator.currentContext!,
            // The fixture wraps the host in another MaterialApp.
            useRootNavigator: false,
            builder: (_) => const SizedBox(
              height: 250,
              child: Center(child: Text('Subtitle menu')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expectRetainedDock();
        unawaited(
          showDialog<void>(
            context: tester.element(find.text('Subtitle menu')),
            useRootNavigator: false,
            builder: (_) => const AlertDialog(content: Text('Subtitle import')),
          ),
        );
        await tester.pumpAndSettle();
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expectRetainedDock();
        final editor = buildAppPageRoute<void>(
          context: tester.element(find.text('Subtitle menu')),
          child: const Scaffold(body: Center(child: Text('Subtitle editor'))),
        );
        unawaited(navigator.currentState!.push(editor));
        await tester.pumpAndSettle();
        expect(find.text('Subtitle editor').hitTestable(), findsOneWidget);
        expect(find.text('Subtitle menu').hitTestable(), findsNothing);
        expectRetainedDock();
        expect(tester.takeException(), isNull);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text('Subtitle menu').hitTestable(), findsOneWidget);
        expectRetainedDock();
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        // The opaque playback page keeps the retained dock below it.
        expect(TickerMode.valuesOf(tester.element(_dock)).enabled, isFalse);
        expectRetainedDock();
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(_dock.hitTestable(), findsOneWidget);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'work detail opened from playback fades in a stationary dock on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        final playback = buildSessionDetailRoute(sessionId: 'dock_session');
        unawaited(navigator.currentState!.push(playback));
        await tester.pumpAndSettle();
        final detail = _detailRoute(navigator);
        unawaited(
          navigator.currentState!.pushAndRemoveUntil(
            detail,
            (route) => route.isFirst,
          ),
        );
        await tester.pump();
        await tester.pump();
        void expectDock() {
          expect(_dock, findsOneWidget);
          expect(
            MobileOverlayInset.of(tester.element(find.text('Detail'))),
            greaterThan(0),
          );
        }

        expect(_dock, findsNothing);
        await tester.pump(const Duration(milliseconds: 150));
        expect(_dock, findsNothing);
        await tester.pump(const Duration(milliseconds: 180));
        await tester.pump();
        expectDock();
        final bounds = tester.getRect(_dock);
        expect(
          bounds.bottom,
          tester.view.physicalSize.height - kMobileDockBottomMargin,
        );
        final fade = tester.widget<FadeTransition>(
          find.ancestor(of: _dock, matching: find.bySubtype<FadeTransition>()),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(fade.opacity.value, inExclusiveRange(0, 1));
        expect(tester.getRect(_dock), bounds);
        await tester.pumpAndSettle();
        expectDock();
        expect(fade.opacity.value, 1);
        expect(tester.getRect(_dock), bounds);
        expect(playback.isActive, false);
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Detail child')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(_dock, findsOneWidget);
        expect(
          tester
              .widget<IgnorePointer>(
                find.byKey(
                  const ValueKey<String>('routed_playback_dock_interaction'),
                  skipOffstage: false,
                ),
              )
              .ignoring,
          true,
        );
        expect(
          Focus.of(tester.element(_content)).descendantsAreFocusable,
          isFalse,
        );
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expectDock();
        expect(
          Focus.of(tester.element(_content)).descendantsAreFocusable,
          isTrue,
        );
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(_dock, findsOneWidget);
        final exitBounds = tester.getRect(_dock);
        expect(exitBounds.width, lessThan(bounds.width));
        expect(fade.opacity.value, 1);
        await tester.pumpAndSettle();
        expect(navigator.currentState!.canPop(), false);
        expect(find.text('Home'), findsOneWidget);
        expect(_dock, findsNothing);

        unawaited(navigator.currentState!.push(_detailRoute(navigator)));
        await tester.pumpAndSettle();
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(_dock), exitBounds);
        await tester.pumpAndSettle();
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'playback work detail return stops at its initial target on $platform',
      (tester) async {
        final geometry = PlaybackDockGeometryController();
        addTearDown(geometry.dispose);
        final navigator = await _pumpHost(
          tester,
          platform,
          geometryController: geometry,
        );
        unawaited(navigator.currentState!.push(_MenuSessionDetailRoute()));
        await tester.pumpAndSettle();
        unawaited(
          navigator.currentState!.pushAndRemoveUntil(
            _detailRoute(navigator),
            (route) => route.isFirst,
          ),
        );
        await tester.pumpAndSettle();
        final destination = geometry.mainDockRect!;
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // A late main-page geometry report must not extend the return motion.
        UiInteractionCoordinator.instance.finishInteractionsForTest();
        geometry.updateMainGeometry(
          coverRect: geometry.mainCoverRect!.translate(0, -80),
          dockRect: destination.translate(0, -80),
          expandedDockRect: geometry.mainExpandedDockRect!.translate(0, -80),
          dockCollapsed: geometry.mainDockCollapsed,
        );
        for (var frame = 0; frame < 14; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          expect(
            tester.getRect(_dock).top,
            greaterThanOrEqualTo(destination.top - 0.01),
          );
        }
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'playing dock content keeps its width through enter and exit on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        unawaited(navigator.currentState!.push(_detailRoute(navigator)));
        await tester.pump();
        await tester.pump();
        expect(_content, findsOneWidget);
        final state = tester.state(_content);
        final contentSize = tester.getSize(_content);
        expect(contentSize.width, greaterThan(200));
        final cover = find.descendant(
          of: _dock,
          matching: find.byKey(
            const ValueKey<String>('active_session_cover_dock_session'),
            skipOffstage: false,
          ),
        );
        void expectVisibleCover({bool interactive = true}) {
          final bounds = tester.getRect(_dock);
          final artwork = tester.getRect(cover);
          expect(artwork.width, closeTo(48, 0.01));
          expect(artwork.height, closeTo(48, 0.01));
          expect(artwork.left, closeTo(bounds.left + 4, 0.01));
          expect(artwork.right, lessThanOrEqualTo(bounds.right - 4 + 0.01));
          expect(
            cover.hitTestable(),
            interactive ? findsOneWidget : findsNothing,
          );
        }

        expectVisibleCover();
        final enteringWidths = <double>[];
        for (var frame = 0; frame < 32; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          enteringWidths.add(tester.getSize(_dock).width);
          expect(tester.getSize(_content), contentSize);
          expect(tester.state(_content), same(state));
          expectVisibleCover();
        }
        expect(enteringWidths.toSet().length, greaterThan(2));
        expect(enteringWidths.last, closeTo(contentSize.width, 0.01));
        navigator.currentState!.pop();
        await tester.pump();
        final exitingWidths = <double>[];
        for (var frame = 0; frame < 14; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          exitingWidths.add(tester.getSize(_dock).width);
          expect(tester.getSize(_content), contentSize);
          expect(tester.state(_content), same(state));
          expectVisibleCover(interactive: false);
        }
        expect(exitingWidths.toSet().length, greaterThan(2));
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'covered dock preserves content and quick route removal disposes it on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        final detail = _detailRoute(navigator);
        unawaited(navigator.currentState!.push(detail));
        await tester.pumpAndSettle();
        final state = tester.state(_content);
        final size = tester.getSize(_content);
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Covered')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final interaction = tester.widget<IgnorePointer>(
          find.byKey(
            const ValueKey<String>('routed_playback_dock_interaction'),
            skipOffstage: false,
          ),
        );
        expect(interaction.ignoring, isTrue);
        expect(tester.state(_content), same(state));
        expect(tester.getSize(_content), size);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(tester.state(_content), same(state));
        navigator.currentState!.removeRoute(detail);
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        final quick = _detailRoute(navigator);
        unawaited(navigator.currentState!.push(quick));
        await tester.pump();
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'reduced motion has one final dock width and cleans up on $platform',
      (tester) async {
        final navigator = await _pumpHost(
          tester,
          platform,
          reducedMotion: true,
        );
        unawaited(navigator.currentState!.push(_detailRoute(navigator)));
        await tester.pumpAndSettle();
        expect(tester.getSize(_dock), tester.getSize(_content));
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'expanded dock uses platform playback controls on detail routes on $platform',
      (tester) async {
        final navigator = await _pumpHost(
          tester,
          platform,
          dockCollapsed: false,
        );
        unawaited(navigator.currentState!.push(_detailRoute(navigator)));
        await tester.pump();
        await tester.pump();
        expect(_dock, findsOneWidget);
        final playButton = find.descendant(
          of: _dock,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                (w.icon == Icons.play_arrow_rounded ||
                    w.icon == Icons.pause_rounded),
          ),
        );
        if (platform == TargetPlatform.windows) {
          expect(playButton, findsNothing);
          await tester.pumpAndSettle();
          expect(playButton, findsNothing);
          navigator.currentState!.pop();
          await tester.pumpAndSettle();
          debugDefaultTargetPlatformOverride = null;
          return;
        }
        expect(playButton, findsWidgets);
        Offset buttonInset(Finder button) {
          final bounds = tester.getRect(_dock);
          return tester.getCenter(button) - bounds.topRight;
        }

        final initialInset = buttonInset(playButton.hitTestable().first);

        for (var frame = 0; frame < 32; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final inset = buttonInset(playButton.hitTestable().first);
          expect(inset.dx, closeTo(initialInset.dx, 0.01));
          expect(inset.dy, closeTo(initialInset.dy, 0.01));
        }

        navigator.currentState!.pop();
        await tester.pump();
        for (var frame = 0; frame < 14; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          final inset = buttonInset(playButton.first);
          expect(inset.dx, closeTo(initialInset.dx, 0.01));
          expect(inset.dy, closeTo(initialInset.dy, 0.01));
        }

        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'work collection routes reuse the shared playback dock transition and stay stationary across nested collection pages on $platform',
      (tester) async {
        final navigator = await _pumpHost(tester, platform);
        PageRoute<void> collectionRoute(String label) => buildAppPageRoute<void>(
          context: navigator.currentContext!,
          settings: const RouteSettings(name: workCollectionRouteName),
          child: Scaffold(body: Text(label)),
        );

        unawaited(navigator.currentState!.push(collectionRoute('Collections')));
        await tester.pump();
        await tester.pump();
        expect(_dock, findsOneWidget);
        final startWidth = tester.getSize(_dock).width;
        await tester.pumpAndSettle();
        final expandedRect = tester.getRect(_dock);
        expect(expandedRect.width, greaterThan(startWidth));

        // Navigating to a single collection shares the expanded dock without jumping.
        unawaited(navigator.currentState!.push(collectionRoute('Group')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(_dock, findsOneWidget);
        expect(tester.getRect(_dock), expandedRect);
        await tester.pumpAndSettle();
        expect(tester.getRect(_dock), expandedRect);

        // Popping back to groups keeps the dock expanded; popping home removes it.
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(_dock, findsOneWidget);
        expect(tester.getRect(_dock), expandedRect);

        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'portrait dock fade mask slides off with departing detail page and clears immediately on non-sliding pop',
    (tester) async {
      final navigator = await _pumpHost(
        tester,
        TargetPlatform.android,
        dockCollapsed: false,
      );
      final maskFinder = find.byKey(
        const ValueKey<String>('routed_playback_dock_fade_mask'),
      );

      // 1. Sliding route (e.g. work detail): mask tracks the page's left edge
      // so it never overlaps the exposed main menu bar on the left.
      unawaited(navigator.currentState!.push(_detailRoute(navigator)));
      await tester.pumpAndSettle();
      expect(maskFinder, findsOneWidget);
      expect(tester.getRect(maskFinder).left, closeTo(0, 0.01));

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(_dock, findsOneWidget);
      expect(maskFinder, findsOneWidget);
      expect(tester.getRect(maskFinder).left, greaterThan(40));

      await tester.pumpAndSettle();
      expect(_dock, findsNothing);
      expect(maskFinder, findsNothing);

      // 2. Non-sliding route (e.g. search): mask dissolves before the main
      // menu bar emerges underneath during pop.
      unawaited(
        navigator.currentState!.push(
          buildAppPageRoute<void>(
            context: navigator.currentContext!,
            settings: const RouteSettings(name: appSearchRouteName),
            slide: false,
            child: const Scaffold(body: Text('Search')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(maskFinder, findsOneWidget);

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(_dock, findsOneWidget);
      expect(maskFinder, findsNothing);

      await tester.pumpAndSettle();
      expect(_dock, findsNothing);
      await tester.pump(UiInteractionCoordinator.instance.idleDelay);
      expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'popping collection and detail routes over MainScreen moves raised playback dock straight up without leftward parallax drift and preserves AppPageTransitionHost',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({'mobile_playback_raised': true});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 820);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      final fixture = AppRuntimeWidgetTestFixture(
        configureSettingsRepository: (settings) {
          settings.showAsmrOne = false;
          settings.showLocalLibrary = true;
        },
      );
      addTearDown(fixture.dispose);
      fixture.settings.syncSlice(isInitialized: true);
      fixture.libraryService.syncSlice(
        isInitialized: true,
        detailRevision: 0,
        treeSnapshotRevision:
            fixture.library.snapshotCacheService.cardSnapshotRevision,
      );
      final session = PlaybackSession(
        id: 'dock_session',
        currentTrackPath: '/audio/dock.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      addTearDown(session.shutdown);
      fixture.playbackService.registerSession(session);

      final navigator = GlobalKey<NavigatorState>();
      final geometry = PlaybackDockGeometryController();
      addTearDown(geometry.dispose);
      final interactionObserver = UiInteractionNavigatorObserver();
      addTearDown(interactionObserver.resetForTest);

      await tester.pumpWidget(
        fixture.build(
          RoutedPlaybackDockHost(
            navigatorKey: navigator,
            geometry: geometry,
            builder: (context, observer, dockGeometry, wrapNavigator) =>
                MaterialApp(
                  navigatorKey: navigator,
                  navigatorObservers: [observer, interactionObserver],
                  theme: ThemeData(
                    pageTransitionsTheme: const PageTransitionsTheme(
                      builders: {
                        TargetPlatform.android: AppPageTransitionsBuilder(),
                      },
                    ),
                  ),
                  builder: (context, child) => wrapNavigator(context, child!),
                  home: MainScreen(playbackDockGeometry: dockGeometry),
                ),
          ),
          overrides: [
            mainOverlayUiProvider.overrideWithValue(
              MainOverlayUiState(
                overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                playingSessionCount: 1,
                hasPlayingAudioSession: true,
                activeSessionCount: 1,
                isInitialized: true,
                startupReady: true,
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(geometry.mainDockRaised, isTrue);
      final restingRect = geometry.mainDockRect!;
      final transitionHostRenderObject = tester.renderObject(
        find.byType(AppPageTransitionHost),
      );

      for (final routeName in [workCollectionRouteName, workDetailRouteName]) {
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              settings: RouteSettings(name: routeName),
              child: Scaffold(body: Text('Route $routeName')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Entering a keyboard dock route must not remount AppPageTransitionHost.
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );

        // MainScreen underneath is shifted left by covered-page parallax, yet
        // the reported resting dock geometry must stay unshifted.
        final mainDockBox = tester.renderObject<RenderBox>(
          find.byKey(
            const ValueKey<String>('mobile_dock_playback'),
            skipOffstage: false,
          ),
        );
        expect(
          mainDockBox.localToGlobal(Offset.zero).dx,
          lessThan(restingRect.left - 80),
        );
        expect(geometry.mainDockRect!.left, closeTo(restingRect.left, 0.01));
        expect(geometry.mainDockRect!.top, closeTo(restingRect.top, 0.01));

        final targetRect = tester.getRect(_dock);
        expect(targetRect.left, closeTo(restingRect.left, 0.01));
        expect(targetRect.top, greaterThan(restingRect.top));

        navigator.currentState!.pop();
        await tester.pump();
        var previousTop = targetRect.top;
        var movedUp = false;
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          final frameRect = tester.getRect(_dock);
          expect(frameRect.left, closeTo(restingRect.left, 0.01));
          expect(frameRect.width, closeTo(restingRect.width, 0.01));
          expect(frameRect.top, lessThanOrEqualTo(previousTop + 0.01));
          if (frameRect.top < targetRect.top - 1) movedUp = true;
          previousTop = frameRect.top;
        }
        expect(movedUp, isTrue);

        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );
      }

      await tester.pump(UiInteractionCoordinator.instance.idleDelay);
      expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'unshiftedPageGlobalOrigin removes route slide offset while preserving outer window frame offset',
    (tester) async {
      final boxKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 32, left: 10),
              child: SizedBox(
                width: 400,
                height: 600,
                child: AppSlideTransition(
                  position: const AlwaysStoppedAnimation<Offset>(
                    Offset(-0.26, 0),
                  ),
                  isRouteTransition: true,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 20, top: 40),
                      child: SizedBox(key: boxKey, width: 100, height: 56),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final box = boxKey.currentContext!.findRenderObject()! as RenderBox;
      // Raw localToGlobal includes the -104px route parallax shift.
      expect(box.localToGlobal(Offset.zero).dx, closeTo(30 - 104, 0.01));
      // Unshifted origin removes route parallax while keeping frame + layout offsets.
      final origin = unshiftedPageGlobalOrigin(box);
      expect(origin.dx, closeTo(30, 0.01));
      expect(origin.dy, closeTo(72, 0.01));
    },
  );

  for (final viewportSize in const [Size(390, 820), Size(600, 900)]) {
    testWidgets(
      'starting playback while CollectionPage covers MainScreen reports unshifted raised dock geometry and pops straight up at ${viewportSize.width.toInt()}x${viewportSize.height.toInt()}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        SharedPreferences.setMockInitialValues({'mobile_playback_raised': true});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = viewportSize;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });

        final fixture = AppRuntimeWidgetTestFixture(
          configureSettingsRepository: (settings) {
            settings.showAsmrOne = false;
            settings.showLocalLibrary = true;
          },
        );
        addTearDown(fixture.dispose);
        fixture.settings.syncSlice(isInitialized: true);
        fixture.libraryService.syncSlice(
          isInitialized: true,
          detailRevision: 0,
          treeSnapshotRevision:
              fixture.library.snapshotCacheService.cardSnapshotRevision,
        );
        final session = PlaybackSession(
          id: 'covered_session_${viewportSize.width.toInt()}',
          currentTrackPath: '/audio/covered.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        addTearDown(session.shutdown);
        final overlayState = ValueNotifier<MainOverlayUiState>(
          const MainOverlayUiState(
            overlaySessions: [],
            playingSessionCount: 0,
            hasPlayingAudioSession: false,
            activeSessionCount: 0,
            isInitialized: true,
            startupReady: true,
          ),
        );
        addTearDown(overlayState.dispose);

        final navigator = GlobalKey<NavigatorState>();
        final geometry = PlaybackDockGeometryController();
        addTearDown(geometry.dispose);
        final interactionObserver = UiInteractionNavigatorObserver();
        addTearDown(interactionObserver.resetForTest);

        await tester.pumpWidget(
          ValueListenableBuilder<MainOverlayUiState>(
            valueListenable: overlayState,
            builder: (context, overlay, _) => fixture.build(
              RoutedPlaybackDockHost(
                navigatorKey: navigator,
                geometry: geometry,
                builder: (context, observer, dockGeometry, wrapNavigator) =>
                    MaterialApp(
                      navigatorKey: navigator,
                      navigatorObservers: [observer, interactionObserver],
                      theme: ThemeData(
                        pageTransitionsTheme: const PageTransitionsTheme(
                          builders: {
                            TargetPlatform.android: AppPageTransitionsBuilder(),
                          },
                        ),
                      ),
                      builder: (context, child) =>
                          wrapNavigator(context, child!),
                      home: MainScreen(playbackDockGeometry: dockGeometry),
                    ),
              ),
              overrides: [mainOverlayUiProvider.overrideWithValue(overlay)],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(geometry.mainDockRect, isNull);

        final transitionHostRenderObject = tester.renderObject(
          find.byType(AppPageTransitionHost),
        );

        // Push CollectionPage with no active playback so MainScreen has not
        // reported any dock geometry yet.
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              settings: const RouteSettings(name: workCollectionRouteName),
              child: const Scaffold(body: Text('Collections')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start playback while MainScreen is fully covered and parallax-shifted.
        fixture.playbackService.registerSession(session);
        overlayState.value = MainOverlayUiState(
          overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
          playingSessionCount: 1,
          hasPlayingAudioSession: true,
          activeSessionCount: 1,
          isInitialized: true,
          startupReady: true,
        );
        await tester.pumpAndSettle();

        final expectedWidth =
            (viewportSize.width - 24).clamp(0.0, 430.0) * 0.96;
        final expectedLeft = (viewportSize.width - expectedWidth) / 2;

        // Raw localToGlobal on MainScreen's dock is shifted left by parallax.
        final mainDockBox = tester.renderObject<RenderBox>(
          find.byKey(
            const ValueKey<String>('mobile_dock_playback'),
            skipOffstage: false,
          ),
        );
        expect(
          mainDockBox.localToGlobal(Offset.zero).dx,
          lessThan(expectedLeft - 80),
        );

        // Reported resting geometry measured while covered must match exact
        // centered width with zero parallax shift.
        expect(geometry.mainDockRect, isNotNull);
        expect(geometry.mainDockRect!.width, closeTo(expectedWidth, 0.01));
        expect(geometry.mainDockRect!.left, closeTo(expectedLeft, 0.01));

        // Push a nested CollectionPage, pop it, then pop back to MainScreen.
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              settings: const RouteSettings(name: workCollectionRouteName),
              child: const Scaffold(body: Text('Collection Group')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );

        navigator.currentState!.pop();
        await tester.pumpAndSettle();

        final targetRect = tester.getRect(_dock);
        expect(targetRect.width, closeTo(expectedWidth, 0.01));
        expect(targetRect.left, closeTo(expectedLeft, 0.01));

        navigator.currentState!.pop();
        await tester.pump();
        var previousTop = targetRect.top;
        var movedUp = false;
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          final frameRect = tester.getRect(_dock);
          expect(frameRect.left, closeTo(expectedLeft, 0.01));
          expect(frameRect.width, closeTo(expectedWidth, 0.01));
          expect(frameRect.top, lessThanOrEqualTo(previousTop + 0.01));
          if (frameRect.top < targetRect.top - 1) movedUp = true;
          previousTop = frameRect.top;
        }
        expect(movedUp, isTrue);

        await tester.pumpAndSettle();
        expect(_dock, findsNothing);
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );

        // Push CollectionPage and interrupt immediately before settling.
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              settings: const RouteSettings(name: workCollectionRouteName),
              child: const Scaffold(body: Text('Collections Interrupted')),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(_dock, findsOneWidget);
        expect(tester.getRect(_dock).left, closeTo(expectedLeft, 0.01));

        navigator.currentState!.pop();
        await tester.pump();
        for (var frame = 0; frame < 16; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (_dock.evaluate().isEmpty) break;
          expect(tester.getRect(_dock).left, closeTo(expectedLeft, 0.01));
          expect(tester.getRect(_dock).width, closeTo(expectedWidth, 0.01));
        }
        await tester.pumpAndSettle();
        expect(_dock, findsNothing);

        // Push and pop AppSearchPage (keyboard dock route, non-sliding) and
        // verify AppPageTransitionHost stays mounted.
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              settings: const RouteSettings(name: appSearchRouteName),
              slide: false,
              child: const Scaffold(body: Text('Search')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(
          tester.renderObject(find.byType(AppPageTransitionHost)),
          same(transitionHostRenderObject),
        );

        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'portrait dock fade mask tracks the sliding page edge in RTL as well as LTR',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 820);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final session = PlaybackSession(
        id: 'rtl_dock_session',
        currentTrackPath: '/audio/rtl.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      addTearDown(session.shutdown);
      fixture.playbackService.registerSession(session);
      final navigator = GlobalKey<NavigatorState>();
      final interactionObserver = UiInteractionNavigatorObserver();
      addTearDown(interactionObserver.resetForTest);
      await tester.pumpWidget(
        fixture.build(
          RoutedPlaybackDockHost(
            navigatorKey: navigator,
            builder: (context, observer, geometry, wrapNavigator) {
              geometry.updateMainGeometry(
                coverRect: const Rect.fromLTWH(24, 756, 48, 48),
                dockRect: const Rect.fromLTWH(20, 752, 350, 56),
                expandedDockRect: const Rect.fromLTWH(20, 752, 350, 56),
              );
              return MaterialApp(
                navigatorKey: navigator,
                navigatorObservers: [observer, interactionObserver],
                builder: (context, child) => Directionality(
                  textDirection: TextDirection.rtl,
                  child: Builder(
                    builder: (context) => wrapNavigator(context, child!),
                  ),
                ),
                home: const Scaffold(body: Text('Home')),
              );
            },
          ),
          overrides: [
            mainOverlayUiProvider.overrideWithValue(
              MainOverlayUiState(
                overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                playingSessionCount: 1,
                hasPlayingAudioSession: true,
                activeSessionCount: 1,
                isInitialized: true,
                startupReady: true,
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final maskFinder = find.byKey(
        const ValueKey<String>('routed_playback_dock_fade_mask'),
      );
      unawaited(
        navigator.currentState!.push(
          buildAppPageRoute<void>(
            context: navigator.currentContext!,
            settings: const RouteSettings(name: workCollectionRouteName),
            child: const Scaffold(body: Text('RTL Collections')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(_dock)),
        TextDirection.rtl,
      );
      expect(maskFinder, findsOneWidget);
      expect(tester.getRect(maskFinder).left, closeTo(0, 0.01));

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(maskFinder, findsOneWidget);
      final maskRect = tester.getRect(maskFinder);
      expect(maskRect.left, greaterThan(40));
      expect(maskRect.right, closeTo(390, 0.01));

      await tester.pumpAndSettle();
      expect(_dock, findsNothing);
      await tester.pump(UiInteractionCoordinator.instance.idleDelay);
      expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
