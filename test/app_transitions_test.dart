import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';

class _StateProbe extends StatefulWidget {
  const _StateProbe({super.key, required this.label});

  final String label;

  @override
  State<_StateProbe> createState() => _StateProbeState();
}

class _StateProbeState extends State<_StateProbe> {
  @override
  Widget build(BuildContext context) => Center(child: Text(widget.label));
}

class _BuildCountingContent extends AppPageContentTransition {
  const _BuildCountingContent({required this.onBuild, required super.child});

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return super.build(context);
  }
}

class _TickingPage extends StatefulWidget {
  const _TickingPage({super.key, required this.onTick, required this.child});

  final VoidCallback onTick;
  final Widget child;

  @override
  State<_TickingPage> createState() => _TickingPageState();
}

class _TickingPageState extends State<_TickingPage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => widget.onTick())..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _DetailPaintProbe extends SingleChildRenderObjectWidget {
  const _DetailPaintProbe({required this.onPaint, required super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _DetailPaintRenderBox(onPaint);
}

class _DetailPaintRenderBox extends RenderProxyBox {
  _DetailPaintRenderBox(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}

class _ListenerCountingController extends AnimationController {
  _ListenerCountingController({required super.vsync})
    : super(duration: kAppMotionSlow);

  final Set<AnimationStatusListener> statusListeners = {};
  int statusListenerAdds = 0;

  @override
  void addStatusListener(AnimationStatusListener listener) {
    statusListenerAdds++;
    statusListeners.add(listener);
    super.addStatusListener(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    statusListeners.remove(listener);
    super.removeStatusListener(listener);
  }
}

class _ListenerCountingMaterialRoute extends MaterialPageRoute<void> {
  _ListenerCountingMaterialRoute({required super.builder});

  late final _ListenerCountingController trackedController;

  @override
  AnimationController createAnimationController() =>
      trackedController = _ListenerCountingController(vsync: navigator!);
}

void main() {
  for (final dpr in [1.0, 1.25, 1.5, 2.0]) {
    testWidgets('Windows fades use the same physical origin at DPR $dpr', (
      tester,
    ) async {
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(64, 64);
      addTearDown(tester.view.reset);
      final routeOpacity = ValueNotifier<double>(1);
      final top = ValueNotifier<double>(10.25 / dpr);
      addTearDown(routeOpacity.dispose);
      addTearDown(top.dispose);
      const marker = SizedBox.square(
        dimension: 4,
        child: ColoredBox(color: Colors.white),
      );
      await tester.pumpWidget(
        Theme(
          data: ThemeData(platform: TargetPlatform.windows),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ColoredBox(
              color: Colors.black,
              child: Transform.translate(
                offset: Offset(10.25 / dpr, 10.6 / dpr),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ValueListenableBuilder(
                    valueListenable: routeOpacity,
                    builder: (context, opacity, child) =>
                        buildAppScaleFadeTransition(
                          context: context,
                          animation: AlwaysStoppedAnimation(opacity),
                          child: child!,
                        ),
                    child: ValueListenableBuilder(
                      valueListenable: top,
                      builder: (context, y, child) => Transform.translate(
                        offset: Offset(0.3 / dpr, y - 10 / dpr),
                        child: child,
                      ),
                      child: const AppAnimatedOpacity(
                        opacity: 1,
                        duration: kAppFadeDuration,
                        child: marker,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<double> light(int x, int y) async =>
          (await tester.runAsync(() async {
            final root = tester.binding.renderViews.single.debugLayer!;
            final scene = root.buildScene(ui.SceneBuilder());
            final image = await scene.toImage(64, 64);
            try {
              final bytes = (await image.toByteData())!;
              return bytes.getUint8((64 * y + x) * 4).toDouble();
            } finally {
              image.dispose();
              scene.dispose();
            }
          }))!;
      expect(await light(10, 11), greaterThan(240));
      expect(await light(10, 10), 0);
      routeOpacity.value = 0.6;
      await tester.pump();
      expect(await light(10, 11), greaterThan(100));
      expect(await light(10, 10), 0);
      routeOpacity.value = 1;
      await tester.pump();
      // A retained fully opaque child must update when its ancestor crosses a
      // physical-pixel boundary, even though that child's opacity is unchanged.
      top.value = 10.75 / dpr;
      await tester.pump();
      expect(await light(10, 11), 0);
      expect(await light(10, 12), greaterThan(240));
    });
  }

  for (final deferred in [true, false]) {
    testWidgets(
      'departing ${deferred ? 'deferred' : 'placeholder'} content releases input and semantics',
      (tester) async {
        final semantics = tester.ensureSemantics();
        var visible = true;
        var taps = 0;
        late StateSetter update;
        final focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  final button = TextButton(
                    focusNode: focus,
                    onPressed: () => taps++,
                    child: const Text('departing action'),
                  );
                  return deferred
                      ? AppDeferredFade(visible: visible, child: button)
                      : PlaceholderContentTransition(
                          showPlaceholder: !visible,
                          placeholder: const Text('replacement'),
                          content: button,
                        );
                },
              ),
            ),
          ),
        );
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasFocus, isTrue);
        update(() => visible = false);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('departing action'), findsOneWidget);
        expect(focus.hasFocus, isFalse);
        expect(find.semantics.byLabel('departing action'), findsNothing);
        await tester.tap(find.text('departing action'), warnIfMissed: false);
        expect(taps, 0);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pumpWidget(const SizedBox());
        semantics.dispose();
        UiInteractionCoordinator.instance.resetForTest();
      },
    );
  }
  setUp(UiInteractionCoordinator.instance.resetForTest);
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  Widget deferredBadge(
    bool visible, {
    bool disableAnimations = false,
    Animation<double>? waitFor,
    double beginScale = 1,
  }) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: AppDeferredFade(
        visible: visible,
        showDelay: kThemeChangeDuration,
        waitFor: waitFor,
        beginScale: beginScale,
        child: const Text('badge'),
      ),
    ),
  );

  testWidgets('selection badge scales with its fade and snaps for reduced motion', (
    tester,
  ) async {
    await tester.pumpWidget(deferredBadge(false, beginScale: 0.86));
    await tester.pumpWidget(deferredBadge(true, beginScale: 0.86));
    await tester.pump(kThemeChangeDuration);
    final badge = find.byType(ScaleTransition);
    double scale() => tester.widget<ScaleTransition>(badge).scale.value;
    expect(scale(), closeTo(0.86, 0.001));
    await tester.pump(const Duration(milliseconds: 80));
    expect(scale(), inExclusiveRange(0.86, 1));
    await tester.pumpWidget(
      deferredBadge(true, beginScale: 0.86, disableAnimations: true),
    );
    expect(scale(), 1);
  });

  testWidgets('cancelled selection and disposal cancel the pending badge', (
    tester,
  ) async {
    await tester.pumpWidget(deferredBadge(false));
    await tester.pumpWidget(deferredBadge(true));
    await tester.pump(kThemeChangeDuration ~/ 2);
    expect(find.text('badge'), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(deferredBadge(false));
    await tester.pump(kThemeChangeDuration + kAppFadeDuration);
    expect(find.text('badge'), findsNothing);
    await tester.pumpWidget(deferredBadge(true));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(kThemeChangeDuration);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fast badge enter preserves the full fade out duration', (
    tester,
  ) async {
    Widget badge(bool visible) => MaterialApp(
      home: AppDeferredFade(
        visible: visible,
        showDelay: kAppSelectionDuration,
        fadeInDuration: kAppMotionFast,
        child: const Text('fast badge'),
      ),
    );
    double opacity() => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('fast badge'),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    await tester.pumpWidget(badge(false));
    await tester.pumpWidget(badge(true));
    await tester.pump(kAppSelectionDuration - const Duration(milliseconds: 1));
    expect(find.text('fast badge'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(opacity(), 0);
    await tester.pump(kAppMotionFast ~/ 2);
    expect(opacity(), closeTo(kAppFadeCurve.transform(0.5), 0.001));
    await tester.pump(kAppMotionFast ~/ 2);
    expect(opacity(), 1);
    await tester.pumpWidget(badge(false));
    await tester.pump(kAppFadeDuration ~/ 2);
    expect(opacity(), closeTo(kAppFadeCurve.transform(0.5), 0.001));
    await tester.pumpAndSettle();
    expect(find.text('fast badge'), findsNothing);
  });

  testWidgets(
    'deferred fade reverses from its current opacity and retains state',
    (tester) async {
      var visible = true;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return AppDeferredFade(
                visible: visible,
                showDelay: kThemeChangeDuration,
                child: const _StateProbe(label: 'retained badge'),
              );
            },
          ),
        ),
      );
      final state = tester.state(find.byType(_StateProbe));
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text('retained badge'),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      update(() => visible = false);
      await tester.pump();
      await tester.pump(kAppFadeDuration ~/ 2);
      final departingOpacity = opacity();
      expect(departingOpacity, closeTo(kAppFadeCurve.transform(0.5), 0.001));
      update(() => visible = true);
      await tester.pump();
      expect(opacity(), departingOpacity);
      expect(tester.state(find.byType(_StateProbe)), same(state));
      await tester.pump(kAppFadeDuration ~/ 2);
      expect(opacity(), 1);
      update(() => visible = false);
      await tester.pump();
      await tester.pump(kAppFadeDuration - const Duration(milliseconds: 1));
      expect(find.text('retained badge'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(opacity(), 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('retained badge'), findsNothing);
    },
  );

  testWidgets(
    'existing badges stay visible and reduced motion skips the wait',
    (tester) async {
      await tester.pumpWidget(deferredBadge(true));
      expect(find.text('badge'), findsOneWidget);
      expect(
        tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: find.text('badge'),
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value,
        1,
      );
      await tester.pumpWidget(deferredBadge(false));
      await tester.pumpAndSettle();
      await tester.pumpWidget(deferredBadge(true));
      await tester.pump(kThemeChangeDuration ~/ 2);
      expect(find.text('badge'), findsNothing);
      await tester.pumpWidget(deferredBadge(true, disableAnimations: true));
      await tester.pumpAndSettle();
      expect(find.text('badge'), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
  );

  testWidgets('hidden deferred fade removes departing content immediately', (
    tester,
  ) async {
    var visible = true;
    var active = true;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return TickerMode(
              enabled: active,
              child: AppDeferredFade(
                visible: visible,
                child: const Text('hidden badge'),
              ),
            );
          },
        ),
      ),
    );
    update(() => visible = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('hidden badge'), findsOneWidget);
    update(() => active = false);
    await tester.pump();
    expect(find.text('hidden badge'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('badge waits for restarted motion before fading in or out', (
    tester,
  ) async {
    final motion = AnimationController(
      vsync: tester,
      duration: const Duration(milliseconds: 600),
      value: 1,
    );
    addTearDown(motion.dispose);
    await tester.pumpWidget(deferredBadge(false, waitFor: motion));
    unawaited(motion.forward(from: 0));
    await tester.pumpWidget(deferredBadge(true, waitFor: motion));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('badge'), findsNothing);
    unawaited(motion.forward(from: 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('badge'), findsNothing);
    await tester.pump(const Duration(milliseconds: 201));
    expect(find.text('badge'), findsOneWidget);
    final fade = find
        .ancestor(of: find.text('badge'), matching: find.byType(FadeTransition))
        .first;
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(kAppFadeDuration);
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    unawaited(motion.forward(from: 0));
    await tester.pumpWidget(deferredBadge(false, waitFor: motion));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    await tester.pumpAndSettle();
    expect(find.text('badge'), findsNothing);
  });

  testWidgets(
    'prepared cached content mounts during the route preparation frame',
    (tester) async {
      final coordinator = UiInteractionCoordinator.instance;
      final navigation = Object();
      coordinator.beginNavigation(navigation);
      await tester.pumpWidget(
        MaterialApp(
          home: AppPageContentTransition.deferred(
            prepared: true,
            placeholder: const Text('waiting'),
            builder: (_) => const _StateProbe(label: 'cached content'),
          ),
        ),
      );
      expect(find.text('cached content'), findsOneWidget);
      expect(find.text('waiting'), findsNothing);
      expect(
        tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: find.byKey(const ValueKey('deferred_content')),
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value,
        1,
      );
      coordinator.cancelNavigation(navigation);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  for (final leave in ['complete', 'hidden', 'dispose', 'reduced']) {
    testWidgets(
      'placeholder fade prepares before motion and releases on $leave',
      (tester) async {
        final coordinator = UiInteractionCoordinator.instance;
        var loading = true;
        var active = true;
        var reduced = false;
        double? initialLayoutOpacity;
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return MediaQuery(
                  data: MediaQueryData(disableAnimations: reduced),
                  child: TickerMode(
                    enabled: active,
                    child: PlaceholderContentTransition(
                      showPlaceholder: loading,
                      placeholder: const Text('waiting'),
                      content: LayoutBuilder(
                        builder: (context, _) {
                          initialLayoutOpacity ??= context
                              .findAncestorWidgetOfExactType<FadeTransition>()
                              ?.opacity
                              .value;
                          return const Text('loaded');
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        expect(find.text('loaded'), findsNothing);
        update(() => loading = false);
        await tester.pump();
        expect(initialLayoutOpacity, 0);
        expect(coordinator.isVisualUpdateDeferred, isTrue);
        expect(coordinator.navigationAllowed.value, isTrue);
        var published = false;
        var feedback = false;
        coordinator.scheduleCommit(
          key: 'catalog',
          structural: true,
          commit: () => published = true,
        );
        coordinator.scheduleCommit(
          key: 'feedback',
          allowDuringInteraction: true,
          commit: () => feedback = true,
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(published, isFalse);
        expect(feedback, isTrue);
        switch (leave) {
          case 'hidden':
            update(() => active = false);
            await tester.pump();
          case 'dispose':
            await tester.pumpWidget(const SizedBox.shrink());
          case 'reduced':
            update(() => reduced = true);
            await tester.pump();
          default:
            await tester.pump(
              kPlaceholderContentTransitionDuration +
                  const Duration(milliseconds: 16),
            );
            await tester.pump(coordinator.idleDelay);
        }
        await tester.pump();
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        expect(published, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(coordinator.isInteracting, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('placeholder and data crossfade in both directions in 300 ms', (
    tester,
  ) async {
    var loading = true;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return PlaceholderContentTransition(
              showPlaceholder: loading,
              placeholder: const Text('skeleton'),
              content: const Text('data'),
            );
          },
        ),
      ),
    );
    double opacity(String label) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text(label),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    final halfFade = kPlaceholderContentTransitionDuration ~/ 2;
    final remainingFade = kPlaceholderContentTransitionDuration - halfFade;
    final expectedHalfProgress = kAppSpringCurve.transform(
      halfFade.inMicroseconds /
          kPlaceholderContentTransitionDuration.inMicroseconds,
    );
    expect(find.text('data'), findsNothing);
    update(() => loading = false);
    await tester.pump();
    expect(opacity('data'), 0);
    expect(opacity('skeleton'), 1);
    await tester.pump();
    await tester.pump(halfFade);
    expect(opacity('data'), closeTo(expectedHalfProgress, 0.001));
    expect(opacity('skeleton'), closeTo(1 - expectedHalfProgress, 0.001));
    await tester.pump(remainingFade);
    expect(opacity('data'), closeTo(1, 0.001));
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('skeleton'), findsNothing);
    expect(opacity('data'), 1);

    update(() => loading = true);
    await tester.pump();
    await tester.pump();
    await tester.pump(halfFade);
    expect(opacity('data'), closeTo(expectedHalfProgress, 0.001));
    expect(opacity('skeleton'), closeTo(1 - expectedHalfProgress, 0.001));
    // A second change reverses continuously from the current opacity.
    update(() => loading = false);
    await tester.pump();
    expect(opacity('data'), closeTo(expectedHalfProgress, 0.001));
    await tester.pumpAndSettle();
    expect(find.text('skeleton'), findsNothing);
    expect(opacity('data'), 1);
    update(() => loading = true);
    await tester.pump();
    await tester.pump();
    await tester.pump(kPlaceholderContentTransitionDuration);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('data'), findsNothing);
    expect(opacity('skeleton'), 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(UiInteractionCoordinator.instance.isVisualUpdateDeferred, isFalse);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'deferred content waits for data and lays out behind its skeleton, reduced=$reduced',
      (tester) async {
        var ready = false;
        var builds = 0;
        double? firstLayoutOpacity;
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return AppPageContentTransition.deferred(
                    isReady: ready,
                    placeholder: const Text('skeleton'),
                    builder: (_) {
                      builds++;
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          firstLayoutOpacity ??= context
                              .findAncestorWidgetOfExactType<FadeTransition>()!
                              .opacity
                              .value;
                          return const _StateProbe(label: 'loaded');
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('skeleton'), findsOneWidget);
        expect(builds, 0);
        update(() => ready = true);
        await tester.pumpAndSettle();
        expect(firstLayoutOpacity, reduced ? 1 : 0);
        expect(find.text('loaded'), findsOneWidget);
        expect(find.text('skeleton'), findsNothing);
        final state = tester.state(find.byType(_StateProbe));

        update(() => ready = false);
        await tester.pumpAndSettle();
        update(() => ready = true);
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(_StateProbe)), same(state));
        expect(find.text('skeleton'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }
  testWidgets(
    'deferred route paints a static shell before mounting its content',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      var builds = 0;
      var placeholderTicks = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [UiInteractionNavigatorObserver()],
          home: const SizedBox(),
        ),
      );
      final route = buildAppPageRoute<void>(
        context: navigator.currentContext!,
        child: Scaffold(
          body: Stack(
            children: [
              AppPageContentTransition.deferred(
                placeholder: _TickingPage(
                  onTick: () => placeholderTicks++,
                  child: const Text('static shell'),
                ),
                builder: (_) {
                  builds++;
                  return const _StateProbe(label: 'deferred content');
                },
              ),
              const Text('page title'),
            ],
          ),
        ),
      );
      unawaited(navigator.currentState!.push(route));
      await tester.pump();
      expect(find.text('page title', skipOffstage: false), findsOneWidget);
      expect(find.text('static shell', skipOffstage: false), findsOneWidget);
      expect(builds, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(builds, 0);
      expect(placeholderTicks, 0);
      await tester.pumpAndSettle();
      expect(find.text('deferred content'), findsOneWidget);
      expect(builds, greaterThan(0));
      expect(find.text('static shell'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'deferred content waits for activation and retains loaded state',
    (tester) async {
      final active = ValueNotifier(false);
      addTearDown(active.dispose);
      var builds = 0;
      Widget host({bool dark = false, bool reduced = false}) => MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, enabled, _) => Offstage(
              offstage: !enabled,
              child: TickerMode(
                enabled: enabled,
                child: AppPageContentTransition.deferred(
                  placeholder: const Text('waiting'),
                  builder: (_) {
                    builds++;
                    return const _StateProbe(label: 'retained content');
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(builds, 0);
      final navigation = Object();
      UiInteractionCoordinator.instance.beginNavigation(navigation);
      active.value = true;
      await tester.pump();
      expect(builds, 0);
      active.value = false;
      await tester.pump();
      UiInteractionCoordinator.instance.endNavigation(navigation);
      await tester.pumpAndSettle();
      expect(builds, 0);
      active.value = true;
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(_StateProbe));
      active.value = false;
      await tester.pumpAndSettle();
      await tester.pumpWidget(host(dark: true, reduced: true));
      active.value = true;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(_StateProbe)), same(state));
      expect(find.text('waiting'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final prepared in [false, true]) {
    testWidgets(
      'deferred body survives tab transition boundaries, prepared=$prepared',
      (tester) async {
        final index = ValueNotifier(0);
        addTearDown(index.dispose);
        var builds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, page) => page == 1
                  ? const Text('other page')
                  : Column(
                      children: [
                        const AppPageHeaderTransition(child: Text('header')),
                        Expanded(
                          child: AppPageContentTransition.deferred(
                            prepared: prepared,
                            placeholder: const Text('waiting'),
                            builder: (_) {
                              builds++;
                              return const _StateProbe(label: 'loaded body');
                            },
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(builds, 1);
        final state = tester.state(find.byType(_StateProbe));
        for (var round = 0; round < 2; round++) {
          index.value = 1;
          await tester.pump();
          expect(builds, 1, reason: 'leave start, round $round');
          await tester.pumpAndSettle();
          expect(builds, 1, reason: 'leave end, round $round');
          index.value = 0;
          await tester.pump();
          expect(builds, 1, reason: 'return start, round $round');
          await tester.pumpAndSettle();
          expect(builds, 1, reason: 'return end, round $round');
          expect(tester.state(find.byType(_StateProbe)), same(state));
        }
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'deferred body retains inherited, provider and parent input updates',
    (tester) async {
      final updates = StreamController<int>.broadcast();
      addTearDown(updates.close);
      final valueProvider = StreamProvider<int>((_) => updates.stream);
      var builds = 0;
      WidgetBuilder body(int input) => (context) {
        builds++;
        final brightness = Theme.of(context).brightness.name;
        final width = MediaQuery.sizeOf(context).width.toInt();
        return Consumer(
          builder: (_, ref, _) => Text(
            '$brightness width=$width input=$input '
            'value=${ref.watch(valueProvider).value ?? 0}',
          ),
        );
      };

      final initialBuilder = body(0);
      Widget host({
        bool dark = false,
        double width = 300,
        WidgetBuilder? builder,
      }) => ProviderScope(
        child: MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 600)),
            child: AppPageContentTransition.deferred(
              placeholder: const Text('waiting'),
              builder: builder ?? initialBuilder,
            ),
          ),
        ),
      );

      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('light width=300 input=0 value=0'), findsOneWidget);
      await tester.pumpWidget(host(dark: true));
      await tester.pumpAndSettle();
      expect(find.text('dark width=300 input=0 value=0'), findsOneWidget);
      await tester.pumpWidget(host(dark: true, width: 420));
      await tester.pumpAndSettle();
      expect(find.text('dark width=420 input=0 value=0'), findsOneWidget);
      final inheritedBuilds = builds;
      updates.add(7);
      await tester.pumpAndSettle();
      expect(find.text('dark width=420 input=0 value=7'), findsOneWidget);
      expect(builds, inheritedBuilds);
      await tester.pumpWidget(host(dark: true, width: 420, builder: body(1)));
      await tester.pumpAndSettle();
      expect(find.text('dark width=420 input=1 value=7'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final dispose in [false, true]) {
    testWidgets(
      'deferred fade releases visual protection when leaving, dispose=$dispose',
      (tester) async {
        final active = ValueNotifier(true);
        addTearDown(active.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder<bool>(
              valueListenable: active,
              builder: (_, enabled, _) => Offstage(
                offstage: !enabled,
                child: TickerMode(
                  enabled: enabled,
                  child: AppPageContentTransition.deferred(
                    placeholder: const Text('skeleton'),
                    builder: (_) => const Text('loaded'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final coordinator = UiInteractionCoordinator.instance;
        expect(coordinator.isVisualUpdateDeferred, isTrue);
        if (dispose) {
          await tester.pumpWidget(const SizedBox.shrink());
        } else {
          active.value = false;
          await tester.pump();
        }
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        expect(coordinator.isInteracting, isFalse);
        if (!dispose) {
          active.value = true;
          await tester.pumpAndSettle();
          expect(find.text('loaded'), findsOneWidget);
          expect(find.text('skeleton'), findsNothing);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('deferred content cancels pending work on disposal', (
    tester,
  ) async {
    final navigation = Object();
    UiInteractionCoordinator.instance.beginNavigation(navigation);
    var builds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AppPageContentTransition.deferred(
          placeholder: const SizedBox(),
          builder: (_) {
            builds++;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(builds, 0);
    expect(UiInteractionCoordinator.instance.pendingCommitCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(UiInteractionCoordinator.instance.pendingCommitCount, 0);
    UiInteractionCoordinator.instance.cancelNavigation(navigation);
    await tester.pumpAndSettle();
    expect(builds, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deferred reduced-motion content mounts during ordinary scroll', (
    tester,
  ) async {
    final scrolling = Object();
    UiInteractionCoordinator.instance.beginInteraction(scrolling);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: AppPageContentTransition.deferred(
            placeholder: const Text('waiting'),
            builder: (_) => const Text('ready'),
          ),
        ),
      ),
    );
    expect(find.text('waiting'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('ready'), findsOneWidget);
    expect(
      tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey('deferred_content')),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value,
      1,
    );
    UiInteractionCoordinator.instance.cancelInteraction(scrolling);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('secondary menu fades over a persistent primary in 300 ms', (
    tester,
  ) async {
    var selected = false;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return AppMenuContentTransition(
              primary: const _StateProbe(label: 'Menu'),
              secondary: selected
                  ? TextButton(onPressed: () {}, child: const Text('Detail'))
                  : null,
            );
          },
        ),
      ),
    );
    final primaryState = tester.state(find.byType(_StateProbe));
    double secondaryOpacity() => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('Detail'),
                matching: find.bySubtype<FadeTransition>(),
              )
              .first,
        )
        .opacity
        .value;

    for (final next in [true, false]) {
      update(() => selected = next);
      await tester.pump();
      expect(secondaryOpacity(), next ? 0 : 1);
      await tester.pump(kAppFadeDuration ~/ 2);
      expect(secondaryOpacity(), closeTo(0.5, 0.03));
      expect(tester.state(find.byType(_StateProbe)), same(primaryState));
      final menuFade = find.descendant(
        of: find.byType(AppMenuContentTransition),
        matching: find.bySubtype<FadeTransition>(),
      );
      expect(menuFade, findsOneWidget);
      expect(
        find.descendant(of: menuFade, matching: find.text('Menu')),
        findsNothing,
      );
      expect(find.text('Menu').hitTestable(), findsNothing);
      await tester.pump(kAppFadeDuration ~/ 2 - const Duration(milliseconds: 1));
      expect(find.text('Detail'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(secondaryOpacity(), next ? 1 : 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(tester.state(find.byType(_StateProbe)), same(primaryState));
      expect(find.text('Detail'), next ? findsOneWidget : findsNothing);
      expect(
        find.text('Menu').hitTestable(),
        next ? findsNothing : findsOneWidget,
      );
    }

    update(() => selected = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final beforeReverse = secondaryOpacity();
    update(() => selected = false);
    await tester.pump();
    expect(secondaryOpacity(), beforeReverse);
    await tester.pumpAndSettle();
    expect(find.text('Detail'), findsNothing);
    expect(tester.state(find.byType(_StateProbe)), same(primaryState));
  });

  testWidgets('menu content switches immediately with reduced motion', (
    tester,
  ) async {
    var selected = false;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return AppMenuContentTransition(
                primary: const _StateProbe(label: 'Menu'),
                secondary: selected ? const Text('Detail') : null,
              );
            },
          ),
        ),
      ),
    );
    final primaryState = tester.state(find.byType(_StateProbe));
    for (final next in [true, false]) {
      update(() => selected = next);
      await tester.pump();
      expect(find.text('Menu'), findsOneWidget);
      expect(tester.state(find.byType(_StateProbe)), same(primaryState));
      expect(find.text('Detail'), next ? findsOneWidget : findsNothing);
      if (next) {
        final fade = find.descendant(
          of: find.byType(AppMenuContentTransition),
          matching: find.bySubtype<FadeTransition>(),
        );
        expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
      }
    }
  });

  testWidgets('scale fade owns and releases curve listeners', (tester) async {
    final first = _ListenerCountingController(vsync: tester);
    final second = _ListenerCountingController(vsync: tester);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    const child = _StateProbe(label: 'curve-child');

    Future<void> rebuild(
      Animation<double> animation, {
      Curve curve = Curves.easeOutCubic,
      Curve reverseCurve = Curves.easeInCubic,
      bool reduced = false,
      double beginScale = 0.94,
    }) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Builder(
            builder: (context) => buildAppScaleFadeTransition(
              context: context,
              animation: animation,
              curve: curve,
              reverseCurve: reverseCurve,
              beginScale: beginScale,
              child: child,
            ),
          ),
        ),
      ),
    );

    await rebuild(first);
    final state = tester.state(find.byType(_StateProbe));
    expect(first.statusListeners, hasLength(1));
    final opacity = tester
        .widget<FadeTransition>(find.bySubtype<FadeTransition>())
        .opacity;
    for (var i = 0; i < 100; i++) {
      await rebuild(first);
    }
    expect(first.statusListeners, hasLength(1));
    expect(
      tester.widget<FadeTransition>(find.bySubtype<FadeTransition>()).opacity,
      same(opacity),
    );
    expect(tester.state(find.byType(_StateProbe)), same(state));

    unawaited(first.forward());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final beforeReverse = opacity.value;
    unawaited(first.reverse());
    expect(opacity.value, beforeReverse);
    await rebuild(first, curve: Curves.linear);
    expect(first.statusListeners, hasLength(1));
    first.stop();

    await rebuild(second, beginScale: 0.8);
    expect(first.statusListeners, isEmpty);
    expect(second.statusListeners, hasLength(1));
    expect(tester.state(find.byType(_StateProbe)), same(state));
    second.value = 0.5;
    expect(
      tester
          .widget<ScaleTransition>(find.byType(ScaleTransition))
          .scale
          .value,
      closeTo(0.8 + 0.2 * Curves.easeOutCubic.transform(0.5), 0.0001),
    );

    await rebuild(second, curve: Curves.linear, reverseCurve: Curves.linear);
    expect(second.statusListeners, isEmpty);
    expect(
      tester
          .widget<FadeTransition>(find.bySubtype<FadeTransition>())
          .opacity
          .value,
      0.5,
    );
    await rebuild(second);
    expect(second.statusListeners, hasLength(1));
    await rebuild(second, reduced: true);
    expect(second.statusListeners, isEmpty);
    expect(find.bySubtype<FadeTransition>(), findsNothing);
    await rebuild(second);
    expect(second.statusListeners, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(second.statusListeners, isEmpty);
  });

  testWidgets('route preparation preserves the full visible animation', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigatorKey, home: const SizedBox()),
    );
    final route = buildAppPageRoute<void>(
      context: navigatorKey.currentContext!,
      child: const _StateProbe(label: 'prepared-route'),
    );
    unawaited(navigatorKey.currentState!.push(route));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('prepared-route', skipOffstage: false), findsOneWidget);
    expect(route.animation!.value, 0);
    expect(route.animation!.status, AnimationStatus.forward);
    await tester.pump(const Duration(milliseconds: 500));
    expect(route.animation!.value, 0);
    await tester.pump(kAppPagePushDuration ~/ 2);
    expect(route.animation!.value, closeTo(0.5, 0.001));
    await tester.pump(kAppPagePushDuration ~/ 2 - const Duration(milliseconds: 2));
    expect(route.animation!.status, AnimationStatus.forward);
    await tester.pump(const Duration(milliseconds: 3));
    expect(route.animation!.status, AnimationStatus.completed);
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(kAppPagePopDuration + const Duration(milliseconds: 1));
    expect(route.animation!.value, 0);
    expect(route.animation!.status, AnimationStatus.reverse);
    await tester.pumpAndSettle();
    expect(find.text('prepared-route'), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'detail route pauses both pages animations and semantics on $platform',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final navigatorKey = GlobalKey<NavigatorState>();
        final focus = FocusNode();
        addTearDown(focus.dispose);
        Widget page(String name, {FocusNode? focusNode}) => Scaffold(
          body: ShimmerLoader(
            child: Focus(
              focusNode: focusNode,
              child: Semantics(label: name, child: const SizedBox.expand()),
            ),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            theme: ThemeData(
              platform: platform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            home: page('detail-origin'),
          ),
        );
        final route = buildAppPageRoute<void>(
          context: navigatorKey.currentContext!,
          child: page('detail-destination', focusNode: focus),
        );
        unawaited(navigatorKey.currentState!.push(route));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final state = tester.state(find.byType(ShimmerLoader).last);
        final shimmerMaskFinder = find.byWidgetPredicate(
          (widget) => widget is ShaderMask,
        );
        expect(shimmerMaskFinder, findsNothing);
        expect(find.bySemanticsLabel('detail-origin'), findsNothing);
        expect(find.bySemanticsLabel('detail-destination'), findsNothing);
        expect(focus.canRequestFocus, isFalse);

        await tester.pump(kAppPagePushDuration - const Duration(milliseconds: 99));
        await tester.pump();
        expect(shimmerMaskFinder, findsOneWidget);
        expect(find.bySemanticsLabel('detail-destination'), findsOneWidget);
        expect(focus.canRequestFocus, isTrue);
        expect(tester.state(find.byType(ShimmerLoader)), same(state));

        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(shimmerMaskFinder, findsNothing);
        expect(find.bySemanticsLabel('detail-origin'), findsNothing);
        expect(find.bySemanticsLabel('detail-destination'), findsNothing);
        expect(focus.canRequestFocus, isFalse);
        await tester.pump(kAppPagePopDuration - const Duration(milliseconds: 99));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        await tester.pump();
        expect(shimmerMaskFinder, findsOneWidget);
        expect(find.bySemanticsLabel('detail-origin'), findsOneWidget);
        semantics.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets('route preserves content and restores input on $platform', (
      tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final focus = FocusNode();
      final text = TextEditingController();
      addTearDown(focus.dispose);
      addTearDown(text.dispose);
      var builds = 0;
      var presses = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          navigatorKey: navigatorKey,
          home: const SizedBox(),
        ),
      );
      unawaited(
        navigatorKey.currentState!.push(
          buildAppPageRoute<void>(
            context: navigatorKey.currentContext!,
            child: Scaffold(
              body: _BuildCountingContent(
                onBuild: () => builds++,
                child: Column(
                  children: [
                    TextField(
                      key: const ValueKey('route-input'),
                      focusNode: focus,
                      controller: text,
                    ),
                    TextButton(
                      onPressed: () => presses++,
                      child: const Text('route-action'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final preparedBuilds = builds;
      expect(preparedBuilds, greaterThan(0));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(builds, preparedBuilds);
      await tester.pumpAndSettle();
      await tester.tap(find.text('route-action'));
      await tester.pump();
      expect(presses, 1);
      final input = find.byKey(const ValueKey('route-input'));
      await tester.tap(input);
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      tester.testTextInput.enterText('作品搜索');
      await tester.pump();
      expect(text.text, '作品搜索');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('first page frame prepares once', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final completed = <int>[];
    Widget page(int i) => Text('prepared-$i');
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 2,
          itemBuilder: (_, i) => page(i),
          onTransitionCompleted: completed.add,
        ),
      ),
    );
    index.value = 1;
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('prepared-1'), findsOneWidget);
    expect(completed, isEmpty);
    expect(UiInteractionCoordinator.instance.isInteracting, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(completed, isEmpty);
    await tester.pump(kAppFadeDuration - const Duration(milliseconds: 1));
    expect(completed, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(completed, [1]);
    await tester.pumpAndSettle();
    index.value = 0;
    await tester.pump();
    await tester.pump(kAppFadeDuration ~/ 2);
    expect(_translationFor(tester, 'prepared-0'), isNot(Offset.zero));
    await tester.pump(kAppFadeDuration ~/ 2 + const Duration(milliseconds: 1));
    expect(completed, [1, 0]);
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
    await tester.pumpAndSettle();
    expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'cached pages prepare at the resized viewport ($platform)',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final size = ValueNotifier<double>(300);
        addTearDown(index.dispose);
        addTearDown(size.dispose);
        final completed = <int>[];
        final builds = [0, 0];
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: ValueListenableBuilder<double>(
                valueListenable: size,
                builder: (_, extent, _) => SizedBox(
                  width: extent,
                  height: extent,
                  child: AppFadeThroughIndexedStack.lazy(
                    indexListenable: index,
                    itemCount: 2,
                    onTransitionCompleted: completed.add,
                    itemBuilder: (_, page) {
                      builds[page]++;
                      return Text('resized-$page');
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        index.value = 1;
        await tester.pumpAndSettle();
        completed.clear();
        size.value = 400;
        await tester.pump();
        index.value = 0;
        await tester.pump(const Duration(milliseconds: 500));
        expect(completed, isEmpty);
        await tester.pump(const Duration(milliseconds: 500));
        expect(completed, isEmpty);
        await tester.pump(kAppFadeDuration - const Duration(milliseconds: 1));
        expect(completed, isEmpty);
        await tester.pump(const Duration(milliseconds: 1));
        expect(completed, [0]);
        expect(builds, [1, 1]);
        expect(find.text('resized-0'), findsOneWidget);
        await tester.pumpAndSettle();
        index.value = 1;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        size.value = 500;
        await tester.pump();
        await tester.pumpAndSettle();
        expect(completed, [0, 1]);
        expect(builds, [1, 1]);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('separate header reuses content between frames', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final builds = [0, 0];
    final paints = [0, 0];
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 2,
          separateHeader: true,
          itemBuilder: (_, page) => Column(
            children: [
              AppPageHeaderTransition(child: Text('header-$page')),
              Expanded(
                child: _BuildCountingContent(
                  onBuild: () => builds[page]++,
                  child: _DetailPaintProbe(
                    onPaint: () => paints[page]++,
                    child: Text('content-$page'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    index.value = 1;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump(const Duration(milliseconds: 30));
    final preparedBuilds = List<int>.of(builds);
    final preparedPaints = List<int>.of(paints);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(builds, preparedBuilds);
    expect(paints, preparedPaints);
    await tester.pumpAndSettle();
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final separateHeader in [false, true]) {
      testWidgets(
        'tab slide freezes internal tickers ($platform, header: $separateHeader)',
        (tester) async {
          final index = ValueNotifier<int>(0);
          addTearDown(index.dispose);
          final ticks = [0, 0];
          final completed = <int>[];
          await tester.pumpWidget(
            MaterialApp(
              home: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 2,
                separateHeader: separateHeader,
                onTransitionCompleted: completed.add,
                itemBuilder: (_, page) => _TickingPage(
                  onTick: () => ticks[page]++,
                  child: AppPageContentTransition(
                    child: Text('ticker-page-$page'),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 30));
          expect(ticks[0], greaterThan(0));
          index.value = 1;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          final frozenTicks = List<int>.of(ticks);
          final initialPosition = _translationFor(tester, 'ticker-page-1');
          await tester.pump(const Duration(milliseconds: 80));
          expect(ticks, frozenTicks);
          expect(
            _translationFor(tester, 'ticker-page-1').dx,
            lessThan(initialPosition.dx),
          );
          await tester.pump(const Duration(milliseconds: 80));
          expect(ticks, frozenTicks);
          await tester.pump(kAppMotionSlow);
          expect(completed, [1]);
          await tester.pump(const Duration(milliseconds: 16));
          expect(ticks[0], frozenTicks[0]);
          expect(ticks[1], greaterThan(frozenTicks[1]));
          expect(
            TickerMode.valuesOf(
              tester.element(find.text('ticker-page-1')),
            ).enabled,
            isTrue,
          );
          await tester.pumpWidget(const SizedBox());
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'ordinary route records its body once while moving on $platform',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        var builds = 0;
        var paints = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            navigatorKey: navigatorKey,
            home: const SizedBox(),
          ),
        );
        final route = MaterialPageRoute<void>(
          builder: (_) => _BuildCountingContent(
            onBuild: () => builds++,
            child: _DetailPaintProbe(
              onPaint: () => paints++,
              child: const ColoredBox(color: Colors.blue),
            ),
          ),
        );
        unawaited(navigatorKey.currentState!.push(route));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        final recordedBuilds = builds;
        final recordedPaints = paints;
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(builds, recordedBuilds);
        expect(paints, recordedPaints);
        await tester.pumpAndSettle();
        navigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('preparing pages follow newest choice and release on dispose', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final created = <int>[];
    final completed = <int>[];
    final coordinator = UiInteractionCoordinator.instance;
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 3,
          onTransitionCompleted: completed.add,
          itemBuilder: (_, page) {
            created.add(page);
            return Text('rapid-prepared-$page');
          },
        ),
      ),
    );
    index.value = 1;
    index.value = 2;
    await tester.pump();
    expect(created, [0, 2]);
    expect(completed, isEmpty);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(completed.last, 0);
    await tester.pump(coordinator.idleDelay);
    expect(coordinator.isInteracting, isFalse);
    index.value = 1;
    var committed = false;
    coordinator.scheduleCommit(
      key: 'disposed-preparation',
      commit: () => committed = true,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(coordinator.isInteracting, isFalse);
    expect(committed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('page routes open in 240 ms and close in 200 ms', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        theme: ThemeData(
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: AppPageTransitionsBuilder(),
              TargetPlatform.windows: AppPageTransitionsBuilder(),
            },
          ),
        ),
        home: const Scaffold(),
      ),
    );

    final navigator = navigatorKey.currentState!;
    final appRoute = buildAppPageRoute<void>(
      context: navigator.context,
      child: const Scaffold(),
    );
    expect(appRoute.transitionDuration, kAppPagePushDuration);
    expect(appRoute.reverseTransitionDuration, kAppPagePopDuration);

    final materialRoute = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(),
    );
    unawaited(navigator.push(materialRoute));
    await tester.pump();
    expect(materialRoute.transitionDuration, kAppPagePushDuration);
    expect(materialRoute.reverseTransitionDuration, kAppPagePopDuration);
    await tester.pumpAndSettle();
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'covered Material route retains animation listeners on $platform',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        final home = _ListenerCountingMaterialRoute(
          builder: (_) => const Scaffold(body: Text('retained-home')),
        );
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            onGenerateInitialRoutes: (_) => [home],
            onGenerateRoute: (_) => home,
            theme: ThemeData(
              platform: platform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final navigator = navigatorKey.currentState!;
        unawaited(
          navigator.push(
            buildAppPageRoute<void>(
              context: navigator.context,
              child: const Scaffold(body: Text('covering-page')),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        for (final closing in [false, true]) {
          if (closing) {
            await tester.pumpAndSettle();
            navigator.pop();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 30));
          }
          final additions = home.trackedController.statusListenerAdds;
          for (var frame = 0; frame < 5; frame++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(
            home.trackedController.statusListenerAdds,
            additions,
            reason:
                'Delegated transition proxies must not resubscribe the '
                'retained home route on every animation frame.',
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('covering-page'), findsNothing);
        expect(find.text('retained-home'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(home.trackedController.statusListeners, isEmpty);
      },
    );
  }

  Widget regions(
    String name, {
    Color? backgroundColor,
    bool transparentPage = false,
    VoidCallback? onBodyBuild,
    VoidCallback? onBodyPaint,
    VoidCallback? onHeaderPaint,
  }) => Scaffold(
    backgroundColor: transparentPage ? Colors.transparent : backgroundColor,
    body: Column(
      children: [
        AppPageHeaderTransition(
          child: _DetailPaintProbe(
            onPaint: onHeaderPaint ?? () {},
            child: SizedBox(
              key: ValueKey('$name-header'),
              width: 100,
              height: 38,
            ),
          ),
        ),
        Expanded(
          child: AppPageContentTransition(
            backgroundColor: transparentPage ? backgroundColor : null,
            child: Builder(
              builder: (context) {
                onBodyBuild?.call();
                return _DetailPaintProbe(
                  onPaint: onBodyPaint ?? () {},
                  child: SizedBox.expand(key: ValueKey('$name-body')),
                );
              },
            ),
          ),
        ),
      ],
    ),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'route exit decelerates without changing duration ($platform)',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            navigatorKey: navigatorKey,
            navigatorObservers: [UiInteractionNavigatorObserver()],
            home: regions('trajectory-home'),
          ),
        );
        final navigator = navigatorKey.currentState!;
        final route = buildAppPageRoute<String>(
          context: navigator.context,
          child: regions('trajectory-detail'),
        );
        expect(
          route.transitionDuration,
          platform == TargetPlatform.windows
              ? const Duration(milliseconds: 200)
              : kAppPagePushDuration,
        );
        expect(
          route.reverseTransitionDuration,
          platform == TargetPlatform.windows
              ? const Duration(milliseconds: 170)
              : kAppPagePopDuration,
        );
        String? popResult;
        var routeCompleted = false;
        unawaited(
          navigator.push(route).then<void>((value) => popResult = value),
        );
        unawaited(route.completed.then<void>((_) => routeCompleted = true));
        await tester.pump();
        await tester.pump();
        await tester.pumpAndSettle();
        final body = find.byKey(const ValueKey('trajectory-detail-body'));
        final width = tester.getSize(body).width;
        final origin = tester.getRect(body).left;
        navigator.pop('closed');
        await tester.pump();
        expect(popResult, 'closed');
        expect(routeCompleted, isFalse);
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isFalse,
        );
        expect(tester.getRect(body).left, closeTo(origin, 0.001));
        final sample = route.reverseTransitionDuration ~/ 3;
        await tester.pump(sample);
        final firstStep = tester.getRect(body).left - origin;
        await tester.pump(sample);
        final secondPosition = tester.getRect(body).left - origin;
        expect(firstStep, greaterThan(width * 0.5));
        expect(firstStep, greaterThan((width - secondPosition) * 2));
        expect(secondPosition, inExclusiveRange(firstStep, width));
        await tester.pump(
          route.reverseTransitionDuration -
              sample * 2 -
              const Duration(milliseconds: 1),
        );
        expect(route.animation!.status, AnimationStatus.reverse);
        var retainedFinalFrame = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          retainedFinalFrame =
              !routeCompleted &&
              route.animation!.value == 0 &&
              route.animation!.status == AnimationStatus.reverse &&
              find
                  .byKey(
                    const ValueKey('trajectory-detail-body'),
                    skipOffstage: false,
                  )
                  .evaluate()
                  .isNotEmpty;
        });
        await tester.pump(const Duration(milliseconds: 1));
        expect(retainedFinalFrame, isTrue);
        await tester.pumpAndSettle();
        expect(routeCompleted, isTrue);
        expect(
          find.byKey(
            const ValueKey('trajectory-detail-body'),
            skipOffstage: false,
          ),
          findsNothing,
        );
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isTrue,
        );
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'route interrupted entrance reverses continuously ($platform)',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            navigatorKey: navigatorKey,
            navigatorObservers: [UiInteractionNavigatorObserver()],
            home: const SizedBox(),
          ),
        );
        final navigator = navigatorKey.currentState!;
        final route = buildAppPageRoute<void>(
          context: navigator.context,
          child: regions('interrupted-trajectory'),
        );
        unawaited(navigator.push(route));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final body = find.byKey(const ValueKey('interrupted-trajectory-body'));
        final beforePop = tester.getRect(body).left;
        navigator.pop();
        await tester.pump();
        expect(tester.getRect(body).left, closeTo(beforePop, 0.001));
        await tester.pump(const Duration(milliseconds: 30));
        expect(tester.getRect(body).left, greaterThan(beforePop));
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey('interrupted-trajectory-body'),
            skipOffstage: false,
          ),
          findsNothing,
        );
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isTrue,
        );
        await tester.pump(UiInteractionCoordinator.instance.idleDelay);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('route activity hosts stay cached between ticks ($platform)', (
      tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          navigatorKey: navigatorKey,
          home: const SizedBox(),
        ),
      );
      final route = buildAppPageRoute<void>(
        context: navigatorKey.currentContext!,
        child: regions('cached-activity'),
      );
      unawaited(navigatorKey.currentState!.push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final body = find.byKey(const ValueKey('cached-activity-body'));
      final hosts = [
        for (final type in [TickerMode, ExcludeFocus, ExcludeSemantics])
          tester.element(
            find.ancestor(of: body, matching: find.byType(type)).first,
          ),
      ];
      hosts.add(
        tester.element(
          find
              .descendant(
                of: find.byElementPredicate((element) => element == hosts[2]),
                matching: find.byType(IgnorePointer),
              )
              .first,
        ),
      );
      final hostWidgets = hosts.map((element) => element.widget).toList();
      final rebuilds = <Element, int>{for (final host in hosts) host: 0};
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (rebuilds.containsKey(element)) {
          rebuilds[element] = rebuilds[element]! + 1;
        }
      };
      try {
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(rebuilds.values, everyElement(0));
        for (var index = 0; index < hosts.length; index++) {
          expect(hosts[index].widget, same(hostWidgets[index]));
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      await tester.pumpAndSettle();
      expect((hosts[0].widget as TickerMode).enabled, isTrue);
      expect((hosts[1].widget as ExcludeFocus).excluding, isFalse);
      expect((hosts[2].widget as ExcludeSemantics).excluding, isFalse);
      expect((hosts[3].widget as IgnorePointer).ignoring, isFalse);
      expect(tester.takeException(), isNull);
    });

    for (final materialRoute in [false, true]) {
      testWidgets(
        'route cache resizes during its slide ($platform, material: $materialRoute)',
        (tester) async {
          setTestViewport(tester, const Size(800, 600));
          final navigatorKey = GlobalKey<NavigatorState>();
          final pageKey = GlobalKey<_TickingPageState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navigatorKey,
              theme: ThemeData(
                pageTransitionsTheme: const PageTransitionsTheme(
                  builders: {
                    TargetPlatform.android: AppPageTransitionsBuilder(),
                    TargetPlatform.windows: AppPageTransitionsBuilder(),
                  },
                ),
              ),
              home: const SizedBox(),
            ),
          );
          final page = _TickingPage(
            key: pageKey,
            onTick: () {},
            child: regions('resizing-detail'),
          );
          final navigator = navigatorKey.currentState!;
          final route = !materialRoute
              ? buildAppPageRoute<void>(context: navigator.context, child: page)
              : MaterialPageRoute<void>(builder: (_) => page);
          unawaited(navigator.push(route));
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          final pageState = pageKey.currentState;
          final body = find.byKey(const ValueKey('resizing-detail-body'));
          final header = find.byKey(const ValueKey('resizing-detail-header'));
          final oldProgress = tester.getRect(body).left / 800;
          expect(oldProgress, greaterThan(0));
          tester.view.physicalSize = const Size(1000, 700);
          await tester.pump();
          expect(pageKey.currentState, same(pageState));
          expect(tester.getRect(body).width, 1000);
          expect(tester.getRect(body).left / 1000, closeTo(oldProgress, 0.001));
          expect(tester.getRect(header).left, closeTo(450, 0.001));
          await tester.pump(const Duration(milliseconds: 30));
          expect(tester.getRect(body).left / 1000, lessThan(oldProgress));
          await tester.pump(kAppMotionSlow);
          await tester.pump();
          expect(tester.getRect(body).left, 0);
          expect(pageKey.currentState, same(pageState));
          navigator.pop();
          await tester.pumpAndSettle();
          expect(pageKey.currentState, isNull);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'routes fade stationary headers and retain prepared frames on $platform',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        final surface = GlobalKey();
        var paints = 0;
        var headerPaints = 0;
        var builds = 0;
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: MaterialApp(
              theme: ThemeData(platform: platform),
              navigatorKey: navigatorKey,
              home: regions('whole-home', backgroundColor: Colors.red),
            ),
          ),
        );
        final route = buildAppPageRoute<void>(
          context: navigatorKey.currentContext!,
          child: regions(
            'whole-detail',
            backgroundColor: Colors.blue,
            transparentPage: true,
            onBodyBuild: () => builds++,
            onBodyPaint: () => paints++,
            onHeaderPaint: () => headerPaints++,
          ),
        );
        expect(
          route.transitionDuration,
          platform == TargetPlatform.windows
              ? const Duration(milliseconds: 200)
              : kAppPagePushDuration,
        );
        expect(
          route.reverseTransitionDuration,
          platform == TargetPlatform.windows
              ? const Duration(milliseconds: 170)
              : kAppPagePopDuration,
        );
        unawaited(navigatorKey.currentState!.push(route));
        await tester.pump(const Duration(milliseconds: 500));
        expect(route.animation!.value, 0);
        await tester.pump(const Duration(milliseconds: 500));
        expect(route.animation!.value, 0);
        expect(
          paints,
          1,
          reason: 'The offscreen page is recorded before moving.',
        );
        final preparedBuilds = builds;
        final headerLeft = tester
            .getRect(find.byKey(const ValueKey('whole-home-header')))
            .left;
        await tester.pump(const Duration(milliseconds: 80));
        final header = find.byKey(const ValueKey('whole-detail-header'));
        final body = find.byKey(const ValueKey('whole-detail-body'));
        expect(tester.getRect(header).left, closeTo(headerLeft, 0.01));
        expect(tester.getRect(body).left, greaterThan(0));
        expect(_effectiveOpacity(tester, header), inExclusiveRange(0, 1));
        final preparedHeaderPaints = headerPaints;
        expect(preparedHeaderPaints, 1);
        expect(
          tester.getRect(header).left,
          closeTo(headerLeft, 0.01),
          reason: 'Header geometry stays fixed while the page moves.',
        );
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        await tester.pump(const Duration(milliseconds: 1));
        expect(route.animation!.status, AnimationStatus.completed);
        expect(builds, preparedBuilds);
        expect(
          paints,
          1,
          reason: 'Translation reuses the recorded page layer.',
        );
        expect(headerPaints, preparedHeaderPaints);

        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(header).left, closeTo(headerLeft, 0.01));
        expect(tester.getRect(body).left, greaterThan(0));
        expect(_effectiveOpacity(tester, header), inExclusiveRange(0, 1));
        var finalFrameRetained = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          finalFrameRetained =
              route.animation!.value == 0 &&
              route.animation!.status == AnimationStatus.reverse &&
              find
                  .byKey(
                    const ValueKey('whole-detail-body'),
                    skipOffstage: false,
                  )
                  .evaluate()
                  .isNotEmpty;
        });
        await tester.pump(
          route.reverseTransitionDuration - const Duration(milliseconds: 149),
        );
        expect(
          finalFrameRetained,
          isTrue,
          reason: 'Pop finalization must not remove the last animated frame.',
        );
        final color = await tester.runAsync(() async {
          final image = await tester
              .renderObject<RenderRepaintBoundary>(find.byKey(surface))
              .toImage();
          final bytes = (await image.toByteData())!;
          final offset =
              ((image.height * 0.75).floor() * image.width +
                  (image.width * 0.5).floor()) *
              4;
          final pixel = Color.fromARGB(
            bytes.getUint8(offset + 3),
            bytes.getUint8(offset),
            bytes.getUint8(offset + 1),
            bytes.getUint8(offset + 2),
          );
          image.dispose();
          return pixel;
        });
        expect(color, const Color(0xfff44336));
        expect(paints, 1, reason: 'Exit also reuses the content recording.');
        expect(headerPaints, preparedHeaderPaints);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('whole-detail-body'), skipOffstage: false),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('route overlays slide in route coordinates on $platform', (
      tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          navigatorKey: navigatorKey,
          home: const ColoredBox(color: Colors.red),
        ),
      );
      final route = buildAppPageRoute<void>(
        context: navigatorKey.currentContext!,
        child: const Stack(
          children: [
            AppPageContentTransition(
              child: SizedBox.expand(key: ValueKey('detail-overlay-body')),
            ),
            Positioned(
              left: 16,
              top: 100,
              width: 120,
              height: 30,
              child: AppPageContentTransition(
                child: ColoredBox(
                  key: ValueKey('detail-narrow-overlay'),
                  color: Colors.orange,
                ),
              ),
            ),
          ],
        ),
      );
      final body = find.byKey(const ValueKey('detail-overlay-body'));
      final overlay = find.byKey(const ValueKey('detail-narrow-overlay'));
      unawaited(navigatorKey.currentState!.push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(body).left, greaterThan(0));
      expect(tester.getRect(overlay).left - tester.getRect(body).left, closeTo(16, 0.001));
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(body).left, greaterThan(0));
      expect(tester.getRect(overlay).left - tester.getRect(body).left, closeTo(16, 0.001));
      await tester.pumpAndSettle();
      expect(overlay, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('routes cancel during preparation and honor reduced motion', (
    tester,
  ) async {
    for (final reduced in [false, true]) {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: const SizedBox(),
          ),
        ),
      );
      final route = buildAppPageRoute<void>(
        context: navigatorKey.currentContext!,
        child: const Text('cancel-whole-detail'),
      );
      if (reduced) expect(route.transitionDuration, Duration.zero);
      unawaited(navigatorKey.currentState!.push(route));
      await tester.pump();
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(
        find.text('cancel-whole-detail', skipOffstage: false),
        findsNothing,
      );
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'cancelling a committed-distance edge swipe keeps the route',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('Home')),
        ),
      );
      final navigator = navigatorKey.currentState!;
      final route = buildAppPageRoute<void>(
        context: navigator.context,
        child: const Scaffold(body: Text('Detail')),
      );
      unawaited(navigator.push(route));
      await tester.pumpAndSettle();
      for (final cancelled in [true, false]) {
        final gesture = await tester.startGesture(const Offset(10, 300));
        await gesture.moveBy(const Offset(45, 0));
        await gesture.moveBy(const Offset(365, 0));
        await tester.pump();
        expect(route.animation!.value, lessThan(0.68));
        if (cancelled) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pumpAndSettle();
        expect(navigator.userGestureInProgress, isFalse);
        expect(find.text('Detail'), cancelled ? findsOneWidget : findsNothing);
        if (cancelled) expect(route.animation!.value, 1);
      }
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'leftward drag in the left edge strip does not start interactive pop',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('Home')),
        ),
      );
      final navigator = navigatorKey.currentState!;
      final route = buildAppPageRoute<void>(
        context: navigator.context,
        child: Scaffold(
          body: SingleChildScrollView(
            controller: scrollController,
            scrollDirection: Axis.horizontal,
            child: const SizedBox(width: 1600, height: 600),
          ),
        ),
      );
      unawaited(navigator.push(route));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(const Offset(24, 300));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      expect(navigator.userGestureInProgress, isFalse);
      expect(route.animation!.value, 1.0);
      expect(scrollController.offset, greaterThan(0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(navigator.userGestureInProgress, isFalse);
    },
    variant: kAndroidPlatform,
  );

  testWidgets('routes release tickers after interrupted entry and removal', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigatorKey, home: const SizedBox()),
    );
    for (final remove in [false, true]) {
      final route = buildAppPageRoute<void>(
        context: navigatorKey.currentContext!,
        child: const Text('interrupted-whole-detail'),
      );
      unawaited(navigatorKey.currentState!.push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(kAppPagePushDuration ~/ 4);
      expect(route.animation!.value, closeTo(0.25, 0.001));
      navigatorKey.currentState!.pop();
      await tester.pump();
      if (remove) navigatorKey.currentState!.removeRoute(route);
      await tester.pumpAndSettle();
      expect(
        find.text('interrupted-whole-detail', skipOffstage: false),
        findsNothing,
      );
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    }
  });

  for (final (platform, materialRoute) in [
    (TargetPlatform.android, false),
    (TargetPlatform.android, true),
    (TargetPlatform.windows, false),
    (TargetPlatform.windows, true),
  ]) {
    testWidgets(
      'route slide preserves page state ($platform, material: $materialRoute)',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            theme: ThemeData(
              platform: platform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            home: const Scaffold(),
          ),
        );
        final navigator = navigatorKey.currentState!;
        const page = _StateProbe(label: 'route-state');
        unawaited(
          navigator.push(
            materialRoute
                ? MaterialPageRoute<void>(builder: (_) => page)
                : buildAppPageRoute<void>(
                    context: navigator.context,
                    child: page,
                  ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final state = tester.state<_StateProbeState>(find.byType(_StateProbe));
        expect(
          find.ancestor(
            of: find.byType(_StateProbe),
            matching: find.byType(AppSlideTransition),
          ),
          findsOneWidget,
        );
        expect(find.byType(ShaderMask), findsNothing);
        await tester.pumpAndSettle();
        expect(
          tester.state<_StateProbeState>(find.byType(_StateProbe)),
          same(state),
        );
        expect(find.byType(ShaderMask), findsNothing);
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.state<_StateProbeState>(find.byType(_StateProbe)),
          same(state),
        );
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'route content slides from the right while narrow headers stay fixed',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: regions('home')),
      );
      final navigator = navigatorKey.currentState!;
      final expectedHeader = tester.getRect(
        find.byKey(const ValueKey('home-header')),
      );
      unawaited(
        navigator.push(
          buildAppPageRoute<void>(
            context: navigator.context,
            child: regions('detail'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      final header = find.byKey(const ValueKey('detail-header'));
      final body = find.byKey(const ValueKey('detail-body'));
      final enteringHeader = tester.getRect(header);
      final enteringBody = tester.getRect(body);
      expect(_effectiveOpacity(tester, header), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      final settledHeader = tester.getRect(header);
      final settledBody = tester.getRect(body);
      expect(enteringHeader, settledHeader);
      expect(enteringBody.left, greaterThan(settledBody.left));
      expect(enteringBody.size, settledBody.size);
      expect(
        find.byKey(const ValueKey('home-header'), skipOffstage: false),
        findsOneWidget,
      );
      navigator.pop();
      await tester.pump();
      await tester.pump(kAppPagePopDuration ~/ 4);
      expect(tester.getRect(header), settledHeader);
      expect(tester.getRect(body).left, greaterThan(settledBody.left));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const ValueKey('home-header'))),
        expectedHeader,
      );
      expect(find.byKey(const ValueKey('home-header')), findsOneWidget);
    },
  );

  testWidgets(
    'detail routes slide opaque body over the old page and fade header',
    (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final surface = GlobalKey();

      Future<Color> pixelAt(double xFraction) async {
        return (await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(surface),
          );
          final image = await boundary.toImage();
          final data = await image.toByteData();
          final x = (image.width * xFraction).floor();
          final offset = ((image.height * 0.75).floor() * image.width + x) * 4;
          final color = Color.fromARGB(
            data!.getUint8(offset + 3),
            data.getUint8(offset),
            data.getUint8(offset + 1),
            data.getUint8(offset + 2),
          );
          image.dispose();
          return color;
        }))!;
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: surface,
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: regions('home', backgroundColor: Colors.red),
          ),
        ),
      );

      unawaited(
        navigatorKey.currentState!.push(
          buildAppPageRoute<void>(
            context: navigatorKey.currentContext!,
            child: regions(
              'detail',
              backgroundColor: Colors.blue,
              transparentPage: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      final body = find.byKey(const ValueKey('detail-body'));
      final header = find.byKey(const ValueKey('detail-header'));
      Future<void> expectOpaqueBodyPixel(double position) async {
        final actual = await pixelAt(position);
        const expected = Colors.blue;
        expect(actual.r, closeTo(expected.r, 1 / 255));
        expect(actual.g, closeTo(expected.g, 1 / 255));
        expect(actual.b, closeTo(expected.b, 1 / 255));
      }

      final midBody = tester.getRect(body);
      final midHeader = tester.getRect(header);
      expect(find.byKey(const ValueKey('home-body')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-header')), findsOneWidget);
      final pushExposedHome = await pixelAt(0.1);
      expect(pushExposedHome.r, inExclusiveRange(0.75, Colors.red.r));
      expect(pushExposedHome.r, greaterThan(pushExposedHome.g * 2));
      expect(pushExposedHome.r, greaterThan(pushExposedHome.b * 2));
      await expectOpaqueBodyPixel(0.9);
      expect(
        find.ancestor(of: header, matching: find.byType(Opacity)),
        findsNothing,
      );
      final headerFades = tester
          .widgetList<FadeTransition>(
            find.ancestor(
              of: header,
              matching: find.byWidgetPredicate((w) => w is FadeTransition),
            ),
          )
          .toList();
      expect(headerFades, hasLength(1));
      expect(headerFades.single.opacity.value, inExclusiveRange(0, 1));
      expect(_effectiveOpacity(tester, header), inExclusiveRange(0, 1));
      expect(_effectiveOpacity(tester, body), 1);
      expect(
        find.ancestor(of: body, matching: find.byType(AppSlideTransition)),
        findsOneWidget,
      );
      expect(find.byType(ShaderMask), findsNothing);
      await tester.pumpAndSettle();
      final settledBody = tester.getRect(body);
      final settledHeader = tester.getRect(header);
      expect(midBody.left, greaterThan(settledBody.left));
      expect(midBody.size, settledBody.size);
      expect(midHeader.left - settledHeader.left, closeTo(0, 0.01));

      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final popBody = tester.getRect(body);
      final popHeader = tester.getRect(header);
      expect(find.byKey(const ValueKey('home-body')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-header')), findsOneWidget);
      for (final popExposedPos in [0.1, 0.9]) {
        final popExposed = await pixelAt(popExposedPos);
        expect(popExposed.r, inInclusiveRange(0.80, Colors.red.r));
        expect(popExposed.r, greaterThan(popExposed.g * 2));
        expect(popExposed.r, greaterThan(popExposed.b * 2));
      }
      await expectOpaqueBodyPixel(0.99);
      expect(popBody.left, greaterThan(settledBody.left));
      expect(popHeader.left - settledHeader.left, closeTo(0, 0.01));
      await tester.pumpAndSettle();
      expect(await pixelAt(0.1), const Color(0xfff44336));
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final size in [const Size(400, 800), const Size(1000, 600)]) {
      testWidgets(
        'route header fades while opaque body slides ($platform, $size)',
        (tester) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final key = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              navigatorKey: key,
              home: const Scaffold(),
            ),
          );
          final route = buildAppPageRoute<void>(
            context: key.currentContext!,
            child: regions('timed'),
          );
          unawaited(key.currentState!.push(route));
          await tester.pump();
          await tester.pump();
          final header = find.byKey(const ValueKey('timed-header'));
          final body = find.byKey(const ValueKey('timed-body'));
          double opacity() => _effectiveOpacity(tester, header);
          expect(opacity(), 0);
          expect(_effectiveOpacity(tester, body), 1);
          final left = tester.getRect(header).left;
          await tester.pump(route.transitionDuration ~/ 2);
          expect(opacity(), closeTo(kAppFadeCurve.transform(0.5), 0.001));
          expect(_effectiveOpacity(tester, body), 1);
          expect(tester.getRect(header).left, closeTo(left, 0.01));
          await tester.pump(route.transitionDuration ~/ 4);
          expect(opacity(), inExclusiveRange(0.5, 1));
          await tester.pump(route.transitionDuration ~/ 4);
          expect(opacity(), 1);
          expect(_effectiveOpacity(tester, body), 1);
          key.currentState!.pop();
          await tester.pump();
          await tester.pump(route.reverseTransitionDuration ~/ 2);
          expect(opacity(), closeTo(kAppFadeCurve.transform(0.5), 0.001));
          expect(tester.getRect(header).left, closeTo(left, 0.01));
          await tester.pumpAndSettle();
          expect(header, findsNothing);
        },
      );
    }
  }

  testWidgets('stacked batch routes fade their headers on push and pop', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigatorKey, home: regions('home')),
    );
    final navigator = navigatorKey.currentState!;
    unawaited(
      navigator.push(
        buildAppPageRoute<void>(
          context: navigator.context,
          child: regions('batch'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      navigator.push(
        buildAppPageRoute<void>(
          context: navigator.context,
          child: regions('detail'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));

    final incoming = find.byKey(const ValueKey('detail-header'));
    final outgoing = find.byKey(
      const ValueKey('batch-header'),
      skipOffstage: false,
    );
    expect(outgoing, findsOneWidget);
    expect(incoming, findsOneWidget);
    double headerOpacity(Finder header) => _effectiveOpacity(tester, header);
    expect(headerOpacity(incoming), inExclusiveRange(0, 1));
    expect(
      headerOpacity(outgoing),
      closeTo(1 - headerOpacity(incoming), 0.001),
    );
    final headerLeft = tester.getRect(outgoing).left;
    expect(tester.getRect(incoming).left, closeTo(headerLeft, 0.01));
    expect(
      find.ancestor(of: incoming, matching: find.byType(AppSlideTransition)),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(headerOpacity(incoming), 1);
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(headerOpacity(incoming), inExclusiveRange(0, 1));
    expect(tester.getRect(incoming).left, closeTo(headerLeft, 0.01));
    await tester.pumpAndSettle();
    expect(incoming, findsNothing);
    expect(headerOpacity(outgoing), 1);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final reduced in [false, true]) {
      testWidgets(
        'search route fades without sliding ($platform, $reduced)',
        (tester) async {
          final navigatorKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              navigatorKey: navigatorKey,
              builder: (_, child) => MediaQuery(
                data: MediaQueryData(disableAnimations: reduced),
                child: child!,
              ),
              home: const Scaffold(),
            ),
          );
          final route = buildAppPageRoute<void>(
            context: navigatorKey.currentContext!,
            slide: false,
            separateHeader: true,
            child: regions('search-fade'),
          );
          unawaited(navigatorKey.currentState!.push(route));
          await tester.pump();
          await tester.pump();
          final body = find.byKey(const ValueKey('search-fade-body'));
          final header = find.byKey(const ValueKey('search-fade-header'));
          final rect = tester.getRect(body);
          expect(_effectiveOpacity(tester, body), reduced ? 1 : 0);
          expect(
            find.ancestor(of: body, matching: find.byType(AppSlideTransition)),
            findsNothing,
          );
          if (!reduced) {
            await tester.pump(route.transitionDuration ~/ 2);
            expect(
              _effectiveOpacity(tester, body),
              closeTo(kAppFadeCurve.transform(0.5), 0.001),
            );
            expect(
              _effectiveOpacity(tester, header),
              closeTo(kAppFadeCurve.transform(0.5), 0.001),
            );
            expect(tester.getRect(body), rect);
            await tester.pump(route.transitionDuration ~/ 2);
            expect(_effectiveOpacity(tester, body), 1);
          }
          navigatorKey.currentState!.pop();
          await tester.pump();
          if (!reduced) {
            await tester.pump(route.reverseTransitionDuration ~/ 2);
            expect(
              _effectiveOpacity(tester, body),
              closeTo(kAppFadeCurve.transform(0.5), 0.001),
            );
            expect(tester.getRect(body), rect);
          }
          await tester.pumpAndSettle();
          expect(body, findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('whole page header crossfades on $platform', (tester) async {
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      Widget page(String name) {
        final title = Text(name, key: ValueKey('$name-title'));
        final leading = IconButton(
          key: ValueKey('$name-leading'),
          onPressed: () {},
          icon: const Icon(Icons.arrow_back),
        );
        final action = IconButton(
          key: ValueKey('$name-action'),
          onPressed: () {},
          icon: const Icon(Icons.more_horiz),
        );
        return Scaffold(
          body: TopPageHeader(
            titleWidget: title,
            leading: leading,
            trailing: action,
          ),
        );
      }

          FadeTransition fade(String name, String part) =>
              tester.widget<FadeTransition>(
                find
                    .ancestor(
                      of: find.byKey(ValueKey('$name-$part')),
                      matching: find.byWidgetPredicate(
                        (widget) => widget is FadeTransition,
                      ),
                    )
                    .first,
              );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                separateHeader: true,
                itemCount: 2,
                itemBuilder: (_, i) => page(i == 0 ? 'first' : 'second'),
              ),
            ),
          );
          index.value = 1;
          await tester.pump();
          await tester.pump();
          final headerRect = tester.getRect(
            find.byKey(const ValueKey('second-title')),
          );
          await tester.pump(const Duration(milliseconds: 70));
          final incoming = fade('second', 'title');
          final outgoing = fade('first', 'title');
          expect(incoming.opacity.value, inExclusiveRange(0, 1));
          expect(
            outgoing.opacity.value,
            closeTo(1 - incoming.opacity.value, 0.001),
          );
          for (final part in ['leading', 'action']) {
            expect(fade('second', part), same(incoming));
            expect(fade('first', part), same(outgoing));
          }
          expect(
            tester.getRect(find.byKey(const ValueKey('second-title'))),
            headerRect,
          );
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.byKey(const ValueKey('second-title'))),
            headerRect,
          );
          expect(fade('second', 'title').opacity.value, 1);
          expect(tester.takeException(), isNull);
        },
      );
  }

  testWidgets('tab headers stay fixed while content slides independently', (
    tester,
  ) async {
    final index = ValueNotifier(0);
    addTearDown(index.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          separateHeader: true,
          itemCount: 2,
          itemBuilder: (_, i) => regions(i == 0 ? 'first' : 'second'),
        ),
      ),
    );
    final expectedHeader = tester.getRect(
      find.byKey(const ValueKey('first-header')),
    );
    index.value = 1;
    await tester.pump();
    final incomingHeaderFade = find.ancestor(
      of: find.byKey(const ValueKey('second-header')),
      matching: find.byWidgetPredicate((widget) => widget is FadeTransition),
    );
    expect(
      tester.widget<FadeTransition>(incomingHeaderFade.first).opacity.value,
      0,
    );
    await tester.pump(const Duration(milliseconds: 70));
    expect(
      tester.getRect(find.byKey(const ValueKey('second-header'))),
      expectedHeader,
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('second-body'))).left,
      greaterThan(0),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const ValueKey('second-body'))).left, 0);
  });

  testWidgets(
    'nested separated regions retain enclosing tab motion',
    (tester) async {
      final outer = ValueNotifier(0);
      final inner = ValueNotifier(0);
      addTearDown(outer.dispose);
      addTearDown(inner.dispose);
      var nestedBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: outer,
            separateHeader: true,
            itemCount: 2,
            itemBuilder: (_, page) => page == 1
                ? regions('outside')
                : AppFadeThroughIndexedStack.lazy(
                    indexListenable: inner,
                    separateHeader: true,
                    itemCount: 2,
                    itemBuilder: (_, page) {
                      nestedBuilds++;
                      return regions('nested-$page');
                    },
                  ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final body = find.byKey(const ValueKey('nested-0-body'));
      final header = find.byKey(const ValueKey('nested-0-header'));
      final headerRect = tester.getRect(header);
      for (final destination in [1, 0]) {
        outer.value = destination;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(_effectiveOpacity(tester, body), 1);
        expect(_effectiveOpacity(tester, header), inExclusiveRange(0, 1));
        expect(tester.getRect(body).left.abs(), greaterThan(1));
        expect(tester.getRect(header), headerRect);
        await tester.pumpAndSettle();
      }
      expect(nestedBuilds, 1);
      inner.value = 1;
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final nextBody = find.byKey(const ValueKey('nested-1-body'));
      expect(_effectiveOpacity(tester, nextBody), 1);
      expect(tester.getRect(nextBody).left, greaterThan(1));
      await tester.pumpAndSettle();
      expect(nestedBuilds, 2);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  for (final hideDuringTransition in [false, true]) {
    testWidgets(
      'muted tab changes release navigation, active=$hideDuringTransition',
      (tester) async {
        final index = ValueNotifier(0);
        final active = ValueNotifier(hideDuringTransition);
        addTearDown(index.dispose);
        addTearDown(active.dispose);
        final completed = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder<bool>(
              valueListenable: active,
              builder: (_, enabled, child) =>
                  TickerMode(enabled: enabled, child: child!),
              child: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 3,
                separateHeader: true,
                onTransitionCompleted: completed.add,
                itemBuilder: (_, page) => regions('muted-$page'),
              ),
            ),
          ),
        );
        index.value = 1;
        await tester.pump();
        if (hideDuringTransition) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          expect(
            UiInteractionCoordinator.instance.navigationAllowed.value,
            isFalse,
          );
          active.value = false;
          await tester.pump();
        }
        expect(completed, [1]);
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isTrue,
        );
        expect(find.byKey(const ValueKey('muted-1-body')), findsOneWidget);
        index.value = 2;
        await tester.pump();
        expect(completed, [1, 2]);
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isTrue,
        );
        active.value = true;
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('muted-2-body')), findsOneWidget);
        expect(
          UiInteractionCoordinator.instance.isVisualUpdateDeferred,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('zero duration switches immediately without motion transitions', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    var completedIndex = -1;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            duration: Duration.zero,
            onTransitionCompleted: (value) => completedIndex = value,
            itemCount: 2,
            itemBuilder: (_, i) => const [
              _StateProbe(label: 'first'),
              _StateProbe(label: 'second'),
            ][i],
          ),
        ),
      ),
    );

    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsNothing);

    index.value = 1;
    await tester.pump();

    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    expect(completedIndex, 1);
    expect(
      find.descendant(
        of: find.byType(AppFadeThroughIndexedStack),
        matching: find.byType(AppSlideTransition),
      ),
      findsNothing,
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'slide goes directly between nonadjacent pages in 300 ms on $platform',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.resetForTest();
        addTearDown(coordinator.resetForTest);
        final builds = <int>[0, 0, 0, 0];
        final completed = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 4,
              onTransitionCompleted: completed.add,
              itemBuilder: (_, page) {
                builds[page]++;
                return Stack(
                  children: [
                    regions('page-$page'),
                    _StateProbe(label: 'state-$page'),
                  ],
                );
              },
            ),
          ),
        );
        final firstState = tester.state(
          find.ancestor(
            of: find.text('state-0'),
            matching: find.byType(_StateProbe),
          ),
        );
        final body = find.byKey(const ValueKey('page-0-body'));
        final width = tester.getSize(body).width;
        final headerLeft = tester
            .getTopLeft(find.byKey(const ValueKey('page-0-header')))
            .dx;
        var idleWork = false;
        index.value = 3;
        coordinator.scheduleAfterIdle(
          key: 'slide-idle-work',
          generation: coordinator.generation,
          priority: 0,
          task: () async => idleWork = true,
        );
        await tester.pump();
        expect(builds, [1, 0, 0, 1]);
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('page-3-body'))).dx,
          width,
        );
        expect(completed, isEmpty);
        expect(coordinator.isInteracting, isTrue);
        await tester.pump();
        await tester.pump(kAppFadeDuration ~/ 2);
        final outgoing = tester.getRect(body);
        final incoming = tester.getRect(
          find.byKey(const ValueKey('page-3-body')),
        );
        expect(outgoing.left, lessThan(0));
        expect(incoming.left, allOf(greaterThan(0), lessThan(width)));
        expect(outgoing.right, closeTo(incoming.left, 0.01));
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('page-3-header'))).dx,
          closeTo(headerLeft + incoming.left, 0.01),
        );
        expect(idleWork, isFalse);
        expect(find.byType(Opacity), findsNothing);
        expect(find.byType(PageView), findsNothing);
        expect(builds, [
          1,
          0,
          0,
          1,
        ], reason: 'Animation frames reuse the page subtree.');
        await tester.pump(kAppFadeDuration ~/ 2 - const Duration(milliseconds: 1));
        expect(completed, isEmpty);
        await tester.pump(const Duration(milliseconds: 2));
        expect(completed, [3]);
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('page-3-body'))).dx,
          0,
        );
        await tester.pump(coordinator.idleDelay);
        await tester.pumpAndSettle();
        expect(idleWork, isTrue);
        expect(coordinator.isInteracting, isFalse);
        index.value = 0;
        await tester.pump();
        expect(tester.getTopLeft(body).dx, -width);
        await tester.pump(kAppFadeDuration ~/ 2);
        expect(
          tester.getRect(find.byKey(const ValueKey('page-3-body'))).left,
          greaterThan(0),
        );
        expect(tester.getRect(body).left, lessThan(0));
        await tester.pumpAndSettle();
        expect(completed, [3, 0]);
        expect(builds, [1, 0, 0, 1]);
        expect(
          tester.state(
            find.ancestor(
              of: find.text('state-0'),
              matching: find.byType(_StateProbe),
            ),
          ),
          same(firstState),
        );
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'slide changes headers independently on $platform',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        var builds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox(
                width: 420,
                height: 500,
                child: AppFadeThroughIndexedStack.lazy(
                  indexListenable: index,
                  itemCount: 4,
                  separateHeader: true,
                  itemBuilder: (_, page) {
                    builds++;
                    return regions('fixed-$page', transparentPage: true);
                  },
                ),
              ),
            ),
          ),
        );
        final oldHeader = find.byKey(const ValueKey('fixed-0-header'));
        final newHeader = find.byKey(const ValueKey('fixed-3-header'));
        final newBody = find.byKey(const ValueKey('fixed-3-body'));
        final headerRect = tester.getRect(oldHeader);
        final left = tester
            .getRect(find.byKey(const ValueKey('fixed-0-body')))
            .left;
        index.value = 3;
        await tester.pump();
        expect(tester.getRect(newHeader), headerRect);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(oldHeader), headerRect);
        expect(tester.getRect(newHeader), headerRect);
        expect(tester.getRect(newBody).left, greaterThan(left));
        final tabFades = find.descendant(
          of: find.byType(AppFadeThroughIndexedStack),
          matching: find.byWidgetPredicate(
            (widget) => widget is FadeTransition,
          ),
        );
        final oldFade = tester.widget<FadeTransition>(
          find.ancestor(of: oldHeader, matching: tabFades),
        );
        final newFade = tester.widget<FadeTransition>(
          find.ancestor(of: newHeader, matching: tabFades),
        );
        expect(oldFade.opacity.value, allOf(greaterThan(0), lessThan(1)));
        expect(
          oldFade.opacity.value + newFade.opacity.value,
          closeTo(1, 0.001),
        );
        expect(_effectiveOpacity(tester, newBody), 1);
        expect(
          find.ancestor(of: newBody, matching: find.byType(Opacity)),
          findsNothing,
        );
        expect(builds, 2);
        await tester.pumpAndSettle();
        index.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(oldHeader), headerRect);
        expect(tester.getRect(newHeader), headerRect);
        expect(
          tester.getRect(find.byKey(const ValueKey('fixed-0-body'))).left,
          lessThan(left),
        );
        await tester.pumpAndSettle();
        expect(builds, 2);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final elapsed in [80, 200]) {
    testWidgets('slide completes the latest rapid switch after $elapsed ms', (
      tester,
    ) async {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      final completed = <int>[];
      final built = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 4,
            onTransitionCompleted: completed.add,
            itemBuilder: (_, page) {
              built.add(page);
              return Text('slide-$page');
            },
          ),
        ),
      );
      index.value = 1;
      await tester.pump();
      await tester.pump();
      await tester.pump(Duration(milliseconds: elapsed));
      final before = _translationFor(tester, 'slide-0');
      index.value = 3;
      await tester.pump();
      expect(_translationFor(tester, 'slide-0'), before);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_translationFor(tester, 'slide-0').dx, lessThan(before.dx));
      expect(find.text('slide-1'), findsOneWidget);
      expect(find.text('slide-2', skipOffstage: false), findsNothing);
      await tester.pumpAndSettle();
      expect(built, [0, 1, 3]);
      expect(completed, [3]);
      expect(find.text('slide-3'), findsOneWidget);
      await tester.pump(coordinator.idleDelay);
      expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      index.value = 0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final beforeReturn = _translationFor(tester, 'slide-3');
      index.value = 3;
      await tester.pump();
      expect(_translationFor(tester, 'slide-3'), beforeReturn);
      await tester.pumpAndSettle();
      expect(completed, [3, 3]);
      expect(find.text('slide-3'), findsOneWidget);
      await tester.pump(coordinator.idleDelay);
      expect(UiInteractionCoordinator.instance.isInteracting, isFalse);
      index.value = 1;
      index.value = 3;
      index.value = 0;
      await tester.pumpAndSettle();
      expect(completed, [3, 3, 0]);
      expect(find.text('slide-0'), findsOneWidget);
      index.value = 1;
      index.value = 0;
      index.value = 1;
      await tester.pumpAndSettle();
      expect(completed, [3, 3, 0, 1]);
      expect(find.text('slide-1'), findsOneWidget);
    });
  }

  testWidgets(
    'same-direction retarget keeps visible content until the next slide',
    (tester) async {
      final index = ValueNotifier(0);
      final completed = <int>[];
      addTearDown(index.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 3,
            separateHeader: true,
            duration: kAppMotionStandard,
            onTransitionCompleted: completed.add,
            itemBuilder: (_, page) => regions('queued-$page'),
          ),
        ),
      );
      for (final destination in [2, 1, 0]) {
        index.value = destination;
        await tester.pumpAndSettle();
      }
      completed.clear();
      index.value = 1;
      await tester.pump();
      const elapsed = Duration(milliseconds: 100);
      await tester.pump(elapsed);
      final body = find.byKey(const ValueKey('queued-1-body'));
      final header = find.byKey(const ValueKey('queued-1-header'));
      final nextBody = find.byKey(const ValueKey('queued-2-body'));
      final left = tester.getTopLeft(body).dx;
      final opacity = _effectiveOpacity(tester, header);
      expect(opacity, inExclusiveRange(0.6, 1));

      index.value = 2;
      await tester.pump();
      expect(tester.getTopLeft(body).dx, left);
      expect(_effectiveOpacity(tester, header), opacity);
      expect(nextBody, findsNothing);
      await tester.pump(
        kAppMotionStandard - elapsed + const Duration(milliseconds: 1),
      );
      expect(tester.getTopLeft(body).dx, closeTo(0, 0.01));
      expect(tester.getTopLeft(nextBody).dx, tester.getSize(body).width);
      expect(completed, isEmpty);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nextBody).dx, 0);
      expect(completed, [2]);
    },
    variant: kBothPlatforms,
  );

  testWidgets('slide keeps its position when retargeted to the other side', (
    tester,
  ) async {
    final index = ValueNotifier<int>(1);
    addTearDown(index.dispose);
    final completed = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 4,
          onTransitionCompleted: completed.add,
          itemBuilder: (_, page) => Text('opposite-$page'),
        ),
      ),
    );
    index.value = 3;
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final before = _translationFor(tester, 'opposite-3');
    index.value = 0;
    await tester.pump();
    expect(
      _translationFor(tester, 'opposite-3').dx,
      closeTo(before.dx, 0.0001),
    );
    await tester.pump();
    expect(find.text('opposite-1'), findsNothing);
    await tester.pump(const Duration(milliseconds: 40));
    final beforeReverse = _translationFor(tester, 'opposite-3');
    index.value = 3;
    await tester.pump();
    expect(_translationFor(tester, 'opposite-3'), beforeReverse);
    await tester.pump(const Duration(milliseconds: 40));
    final beforeResume = _translationFor(tester, 'opposite-3');
    index.value = 0;
    await tester.pump();
    expect(_translationFor(tester, 'opposite-3'), beforeResume);
    await tester.pumpAndSettle();
    expect(completed, [0]);
    expect(find.text('opposite-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final separateHeader in [false, true]) {
    for (final elapsed in [80, 150, 200]) {
      testWidgets(
        'warm retarget preserves body position and independent header fade after $elapsed ms '
        '(separate header: $separateHeader)',
        (tester) async {
          final index = ValueNotifier<int>(1);
          addTearDown(index.dispose);
          await tester.pumpWidget(
            MaterialApp(
              home: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 4,
                separateHeader: separateHeader,
                itemBuilder: (_, page) => regions('warm-$page'),
              ),
            ),
          );
          // Prepare both destinations so retargeting happens in this frame.
          for (final destination in [0, 3, 1]) {
            index.value = destination;
            await tester.pumpAndSettle();
          }
          final incoming = find.byKey(const ValueKey('warm-3-body'));
          final header = find.byKey(const ValueKey('warm-3-header'));
          index.value = 3;
          await tester.pump();
          await tester.pump(Duration(milliseconds: elapsed));
          final beforeRect = tester.getRect(incoming);
          expect(_effectiveOpacity(tester, incoming), 1);
          final beforeHeader = _effectiveOpacity(tester, header);
          expect(beforeHeader, separateHeader ? inExclusiveRange(0, 1) : 1);
          index.value = 0;
          await tester.pump();
          expect(
            tester.getRect(incoming).left,
            closeTo(beforeRect.left, 0.001),
          );
          expect(_effectiveOpacity(tester, incoming), 1);
          expect(
            _effectiveOpacity(tester, header),
            closeTo(beforeHeader, 0.001),
          );
          await tester.pump(const Duration(milliseconds: 10));
          final beforeReverse = _effectiveOpacity(tester, header);
          expect(beforeReverse, separateHeader ? lessThan(beforeHeader) : 1);
          expect(_effectiveOpacity(tester, incoming), 1);
          expect(tester.getRect(incoming).left, greaterThan(beforeRect.left));
          final reverseRect = tester.getRect(incoming);
          index.value = 3;
          await tester.pump();
          expect(
            _effectiveOpacity(tester, header),
            closeTo(beforeReverse, 0.001),
          );
          expect(_effectiveOpacity(tester, incoming), 1);
          expect(
            tester.getRect(incoming).left,
            closeTo(reverseRect.left, 0.001),
          );
          await tester.pump(const Duration(milliseconds: 10));
          final beforeResume = _effectiveOpacity(tester, header);
          expect(beforeResume, separateHeader ? greaterThan(beforeReverse) : 1);
          expect(_effectiveOpacity(tester, incoming), 1);
          expect(tester.getRect(incoming).left, lessThan(reverseRect.left));
          index.value = 0;
          await tester.pump();
          expect(
            _effectiveOpacity(tester, header),
            closeTo(beforeResume, 0.001),
          );
          expect(_effectiveOpacity(tester, incoming), 1);
          await tester.pumpAndSettle();
          expect(
            _effectiveOpacity(
              tester,
              find.byKey(const ValueKey('warm-0-body')),
            ),
            1,
          );
          // A later ordinary transition uses the standard curve again.
          index.value = 3;
          await tester.pump();
          await tester.pump(kAppFadeDuration ~/ 2);
          expect(
            _effectiveOpacity(tester, header),
            separateHeader ? closeTo(kAppSpringCurve.transform(0.5), 0.001) : 1,
          );
          expect(_effectiveOpacity(tester, incoming), 1);
          expect(
            tester.getRect(incoming).left / tester.getSize(incoming).width,
            closeTo(1 - kAppSpringCurve.transform(0.5), 0.001),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final (zeroDuration, separateHeader) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
      'disabling tab motion finishes an active transition, zeroDuration=$zeroDuration, separateHeader=$separateHeader',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final completed = <int>[];
        late StateSetter update;
        var reduced = false;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return MediaQuery(
                  data: MediaQueryData(
                    disableAnimations: reduced && !zeroDuration,
                  ),
                  child: AppFadeThroughIndexedStack.lazy(
                    separateHeader: separateHeader,
                    duration: reduced && zeroDuration
                        ? Duration.zero
                        : kAppFadeDuration,
                    indexListenable: index,
                    itemCount: 3,
                    onTransitionCompleted: completed.add,
                    itemBuilder: (_, page) => Text('motion-$page'),
                  ),
                );
              },
            ),
          ),
        );
        index.value = 1;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(completed, isEmpty);
        update(() => reduced = true);
        await tester.pump();
        expect(completed, [1]);
        expect(find.text('motion-0'), findsNothing);
        expect(find.text('motion-1'), findsOneWidget);
        expect(tester.binding.transientCallbackCount, 0);
        index.value = 2;
        await tester.pump();
        expect(completed, [1, 2]);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  for (final separateHeader in [false, true]) {
    testWidgets(
      'slide respects reduced motion, separateHeader=$separateHeader',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final completed = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: AppFadeThroughIndexedStack.lazy(
                separateHeader: separateHeader,
                indexListenable: index,
                itemCount: 4,
                onTransitionCompleted: completed.add,
                itemBuilder: (_, page) => Text('reduced-$page'),
              ),
            ),
          ),
        );
        index.value = 3;
        await tester.pump();
        expect(find.text('reduced-3'), findsOneWidget);
        expect(find.text('reduced-0'), findsNothing);
        expect(completed, [3]);
        expect(
          tester
              .widgetList<AppSlideTransition>(
                find.ancestor(
                  of: find.text('reduced-3'),
                  matching: find.byType(AppSlideTransition),
                ),
              )
              .every((widget) => widget.position.value == Offset.zero),
          isTrue,
        );
        expect(tester.binding.transientCallbackCount, 0);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'tabs switch immediately and preserve cached page state, separateHeader=$separateHeader',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        const firstKey = ValueKey<String>('instant-first-state');
        final completed = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              separateHeader: separateHeader,
              indexListenable: index,
              duration: Duration.zero,
              itemCount: 2,
              onTransitionCompleted: completed.add,
              itemBuilder: (_, pageIndex) => pageIndex == 0
                  ? const _StateProbe(key: firstKey, label: 'first')
                  : const _StateProbe(label: 'second'),
            ),
          ),
        );
        final originalState = tester.state<_StateProbeState>(
          find.byKey(firstKey),
        );
        index.value = 1;
        await tester.pump();
        expect(find.text('second'), findsOneWidget);
        expect(find.text('first'), findsNothing);
        expect(completed, [1]);
        expect(find.byType(ShaderMask), findsNothing);
        expect(
          find.descendant(
            of: find.byType(AppFadeThroughIndexedStack),
            matching: find.byType(AppSlideTransition),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byType(AppFadeThroughIndexedStack),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );
        expect(tester.binding.transientCallbackCount, 0);
        index.value = 0;
        await tester.pump();
        expect(find.text('first'), findsOneWidget);
        expect(find.text('second'), findsNothing);
        expect(completed, [1, 0]);
        expect(
          tester.state<_StateProbeState>(find.byKey(firstKey)),
          same(originalState),
        );
      },
    );
  }

  testWidgets(
    'slides in index order, keeps page states, and completes latest switch',
    (tester) async {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      var completedIndex = -1;
      final firstKey = GlobalKey<_StateProbeState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              onTransitionCompleted: (value) => completedIndex = value,
              itemCount: 3,
              itemBuilder: (_, i) => [
                _StateProbe(key: firstKey, label: 'first'),
                const _StateProbe(label: 'second'),
                const _StateProbe(label: 'third'),
              ][i],
            ),
          ),
        ),
      );

      final originalState = firstKey.currentState;
      index.value = 1;
      await tester.pump();

      expect(find.text('first'), findsOneWidget);
      expect(find.text('second'), findsOneWidget);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final outgoingTranslation = _translationFor(tester, 'first');
      final incomingTranslation = _translationFor(tester, 'second');
      expect(outgoingTranslation.dx, lessThan(0));
      expect(incomingTranslation.dx, greaterThan(0));
      expect(
        outgoingTranslation.dx.abs(),
        lessThan(incomingTranslation.dx.abs()),
      );
      expect(_opacityFor(tester, 'second'), 1);
      expect(_paintOrder(tester).last, const ValueKey('app_indexed_page_1'));
      expect(
        find.descendant(
          of: find.byType(AppFadeThroughIndexedStack),
          matching: find.byType(ScaleTransition),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AppFadeThroughIndexedStack),
          matching: find.byType(PageView),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AppFadeThroughIndexedStack),
          matching: find.byType(GestureDetector),
        ),
        findsNothing,
      );

      index.value = 2;
      await tester.pump();
      await tester.pump();
      expect(find.text('second'), findsOneWidget);
      expect(find.text('third'), findsNothing);
      expect(find.text('third', skipOffstage: false), findsOneWidget);
      await tester.pumpAndSettle();

      expect(completedIndex, 2);
      expect(firstKey.currentState, same(originalState));
      expect(find.text('third'), findsOneWidget);
    },
  );

  testWidgets(
    'lazy stack builds the active item once and preserves cached pages',
    (tester) async {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      final buildCounts = <int>[0, 0, 0];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 3,
              itemBuilder: (context, itemIndex) {
                buildCounts[itemIndex]++;
                return Text('lazy-$itemIndex');
              },
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(buildCounts, <int>[1, 0, 0]);
      expect(_paintOrder(tester), [const ValueKey('app_indexed_page_0')]);
      index.value = 1;
      await tester.pump();
      expect(buildCounts, <int>[1, 1, 0]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(buildCounts, <int>[1, 1, 0]);

      await tester.pumpAndSettle();
      expect(buildCounts[2], 0);
      expect(_paintOrder(tester), [
        const ValueKey('app_indexed_page_0'),
        const ValueKey('app_indexed_page_1'),
      ]);

      index.value = 0;
      await tester.pumpAndSettle();
      expect(buildCounts, <int>[1, 1, 0]);
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'lazy revisions update only visible pages and retain state on $platform',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final revision = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        addTearDown(revision.dispose);
        final builds = [0, 0];
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: ValueListenableBuilder<int>(
              valueListenable: revision,
              builder: (_, version, _) => AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 2,
                contentRevision: version,
                itemBuilder: (_, page) {
                  builds[page]++;
                  return _StateProbe(
                    key: ValueKey(page),
                    label: 'revision-$version-page-$page',
                  );
                },
              ),
            ),
          ),
        );
        final firstState = tester.state(find.byKey(const ValueKey(0)));
        index.value = 1;
        await tester.pumpAndSettle();
        final secondState = tester.state(find.byKey(const ValueKey(1)));
        index.value = 0;
        await tester.pumpAndSettle();
        expect(builds, [1, 1]);

        revision.value = 1;
        await tester.pumpAndSettle();
        revision.value = 2;
        await tester.pumpAndSettle();
        expect(builds, [3, 1]);
        expect(find.text('revision-2-page-0'), findsOneWidget);
        expect(
          find.text('revision-0-page-1', skipOffstage: false),
          findsOneWidget,
        );
        expect(tester.state(find.byKey(const ValueKey(0))), same(firstState));

        index.value = 1;
        await tester.pump();
        expect(builds, [3, 2]);
        expect(find.text('revision-2-page-1'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(tester.state(find.byKey(const ValueKey(1))), same(secondState));
        for (var i = 0; i < 2; i++) {
          index.value = 0;
          await tester.pumpAndSettle();
          index.value = 1;
          await tester.pumpAndSettle();
        }
        expect(builds, [3, 2]);
        index.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        revision.value = 3;
        index.value = 1;
        await tester.pumpAndSettle();
        expect(find.text('revision-3-page-1'), findsOneWidget);
        expect(tester.state(find.byKey(const ValueKey(1))), same(secondState));
        index.value = 0;
        await tester.pumpAndSettle();
        expect(find.text('revision-3-page-0'), findsOneWidget);
        expect(tester.state(find.byKey(const ValueKey(0))), same(firstState));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'idle and resume do not build unvisited pages on $platform',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final builds = [0, 0, 0];
        final layouts = [0, 0, 0];
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 3,
              itemBuilder: (_, page) {
                builds[page]++;
                return LayoutBuilder(
                  builder: (_, constraints) {
                    layouts[page]++;
                    return _StateProbe(
                      key: ValueKey(page),
                      label: 'on-demand-$page',
                    );
                  },
                );
              },
            ),
          ),
        );
        final retained = tester.state(find.byKey(const ValueKey(0)));
        await tester.pump(const Duration(minutes: 30));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(minutes: 30));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        expect(builds, [1, 0, 0]);
        expect(layouts, [1, 0, 0]);

        // Navigate before the first resumed frame, without idle preloading.
        index.value = 1;
        await tester.pump();
        expect(builds, [1, 1, 0]);
        expect(layouts, [1, 1, 0]);
        await tester.pumpAndSettle();
        index.value = 0;
        await tester.pumpAndSettle();
        expect(builds, [1, 1, 0]);
        expect(tester.state(find.byKey(const ValueKey(0))), same(retained));
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }
  testWidgets('zero duration does not prepare or flash neighbouring content', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final builds = [0, 0];
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          duration: Duration.zero,
          itemCount: 2,
          itemBuilder: (_, page) {
            builds[page]++;
            return Text('instant-idle-$page');
          },
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(builds, [1, 0]);
    expect(find.text('instant-idle-0'), findsOneWidget);
    expect(find.text('instant-idle-1', skipOffstage: false), findsNothing);
    index.value = 1;
    await tester.pump();
    expect(find.text('instant-idle-1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('lazy stack skips unvisited pages during rapid switching', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final created = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 3,
          itemBuilder: (_, index) {
            created.add(index);
            return _StateProbe(label: 'lazy-$index');
          },
        ),
      ),
    );
    index.value = 1;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    index.value = 2;
    await tester.pumpAndSettle();
    expect(created, [0, 1, 2]);
    expect(find.text('lazy-2'), findsOneWidget);
    expect(find.text('lazy-1', skipOffstage: false), findsOneWidget);
  });

  testWidgets(
    'Windows tab headers use opacity only while fading',
    (tester) async {
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Padding(
            padding: const EdgeInsets.only(top: 30),
            child: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, page) => Align(
                alignment: Alignment.topLeft,
                child: AppPageHeaderTransition(child: Text('header-$page')),
              ),
            ),
          ),
        ),
      );

      OpacityLayer headerLayer(int page) {
        final header = find.text('header-$page');
        final fade = find.ancestor(
          of: header,
          matching: find.byWidgetPredicate(
            (widget) => widget is FadeTransition,
          ),
        );
        return tester.renderObject<RenderAnimatedOpacity>(fade).debugLayer!
            as OpacityLayer;
      }

      expect(tester.getTopLeft(find.text('header-0')).dy, 30);
      expect(headerLayer(0).alpha, 255);
      expect(headerLayer(0).engineLayer, isA<ui.OffsetEngineLayer>());

      index.value = 1;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 150));
      for (final page in [0, 1]) {
        expect(headerLayer(page).alpha, inExclusiveRange(0, 255));
        expect(headerLayer(page).engineLayer, isA<ui.OpacityEngineLayer>());
      }

      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('header-1')).dy, 30);
      expect(headerLayer(1).alpha, 255);
      expect(headerLayer(1).engineLayer, isA<ui.OffsetEngineLayer>());
    },
    variant: kWindowsPlatform,
  );

  testWidgets('lifted headers visit hidden ancestry once per paint', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final reads = List<int>.filled(8, 0);
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: reads.length,
          separateHeader: true,
          itemBuilder: (_, page) => Column(
            children: [
              _AncestorReadProbe(
                onRead: () => reads[page]++,
                child: AppPageHeaderTransition(
                  child: Text('paint-header-$page'),
                ),
              ),
              Expanded(
                child: AppPageContentTransition(
                  child: Text('paint-body-$page'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    for (var page = 1; page < reads.length; page++) {
      index.value = page;
      await tester.pumpAndSettle();
    }
    final host = tester.renderObject(find.byType(AppPageTransitionHost).first);
    for (var frame = 0; frame < 3; frame++) {
      reads.fillRange(0, reads.length, 0);
      host.markNeedsPaint();
      await tester.pump();
      expect(reads.take(reads.length - 1), everyElement(0));
    }
    index.value = 0;
    await tester.pump();
    await tester.pump(kAppFadeDuration ~/ 2);
    for (var frame = 0; frame < 3; frame++) {
      reads.fillRange(0, reads.length, 0);
      host.markNeedsPaint();
      await tester.pump();
      expect(reads.sublist(1, reads.length - 1), everyElement(1));
    }
    await tester.pumpAndSettle();
    expect(find.text('paint-header-0'), findsOneWidget);
    reads.fillRange(0, reads.length, 0);
    host.markNeedsPaint();
    await tester.pump();
    expect(reads.skip(1), everyElement(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached hidden pages do not layout during switching or resize', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    final size = ValueNotifier<double>(300);
    addTearDown(index.dispose);
    addTearDown(size.dispose);
    final layouts = <int>[0, 0, 0];
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: ValueListenableBuilder<double>(
            valueListenable: size,
            builder: (_, extent, _) => SizedBox(
              width: extent,
              height: extent,
              child: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 3,
                itemBuilder: (_, page) => LayoutBuilder(
                  builder: (_, constraints) {
                    layouts[page]++;
                    return Text('page-$page width=${constraints.maxWidth}');
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    index.value = 1;
    await tester.pumpAndSettle();
    final hiddenLayouts = layouts[0];
    size.value = 400;
    await tester.pump();
    expect(layouts[0], hiddenLayouts);
    expect(find.text('page-1 width=400.0'), findsOneWidget);
    index.value = 2;
    await tester.pumpAndSettle();
    expect(layouts[0], hiddenLayouts);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(find.text('page-0 width=400.0'), findsOneWidget);
    expect(layouts[0], greaterThan(hiddenLayouts));
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden motion regions reuse their configuration', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    final builds = [0, 0, 0];
    await tester.pumpWidget(
      MaterialApp(
        home: AppFadeThroughIndexedStack.lazy(
          indexListenable: index,
          itemCount: 3,
          separateHeader: true,
          itemBuilder: (_, page) => Column(
            children: [
              AppPageHeaderTransition(child: Text('cached-header-$page')),
              Expanded(
                child: _BuildCountingContent(
                  onBuild: () => builds[page]++,
                  child: Text('cached-content-$page'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    index.value = 1;
    await tester.pumpAndSettle();
    final hiddenBuilds = builds[0];
    index.value = 2;
    await tester.pumpAndSettle();
    index.value = 1;
    await tester.pumpAndSettle();
    expect(builds[0], hiddenBuilds);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(find.text('cached-content-0'), findsOneWidget);
    expect(builds[0], greaterThan(hiddenBuilds));
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden cached pages pause provider subscriptions until return', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    final updates = StreamController<int>.broadcast();
    final valueProvider = StreamProvider<int>((_) => updates.stream);
    final builds = <int>[0, 0];
    addTearDown(index.dispose);
    addTearDown(updates.close);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 2,
            itemBuilder: (_, page) => Consumer(
              builder: (_, ref, _) {
                builds[page]++;
                return Text(
                  'page-$page value=${ref.watch(valueProvider).value}',
                );
              },
            ),
          ),
        ),
      ),
    );
    updates.add(1);
    await tester.pump();
    index.value = 1;
    await tester.pumpAndSettle();
    final hiddenBuilds = builds[0];
    final activeBuilds = builds[1];
    updates.add(2);
    await tester.pump();
    await tester.pump();
    expect(builds[0], hiddenBuilds);
    expect(builds[1], greaterThan(activeBuilds));
    index.value = 0;
    await tester.pumpAndSettle();
    expect(find.text('page-0 value=2'), findsOneWidget);
  });

  testWidgets('lazy pages preserve scroll and use the latest theme on return', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    final dark = ValueNotifier<bool>(false);
    final scroll = ScrollController();
    addTearDown(index.dispose);
    addTearDown(dark.dispose);
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: dark,
        builder: (_, isDark, _) => MaterialApp(
          theme: ThemeData(
            brightness: isDark ? Brightness.dark : Brightness.light,
          ),
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 2,
            itemBuilder: (_, page) => page == 1
                ? const Text('second')
                : Builder(
                    builder: (context) => ListView.builder(
                      controller: scroll,
                      itemExtent: 60,
                      itemCount: 60,
                      itemBuilder: (_, row) =>
                          Text('${Theme.of(context).brightness.name} row-$row'),
                    ),
                  ),
          ),
        ),
      ),
    );
    scroll.jumpTo(600);
    await tester.pump();
    index.value = 1;
    await tester.pumpAndSettle();
    dark.value = true;
    await tester.pumpAndSettle();
    expect(scroll.offset, 600);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(scroll.offset, 600);
    expect(find.text('dark row-10'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lazy stack keeps remaining states when its page count changes', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    final count = ValueNotifier<int>(3);
    addTearDown(index.dispose);
    addTearDown(count.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<int>(
          valueListenable: count,
          builder: (context, itemCount, _) => AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: itemCount,
            duration: Duration.zero,
            itemBuilder: (_, itemIndex) =>
                _StateProbe(label: 'page-$itemIndex'),
          ),
        ),
      ),
    );
    final firstState = tester.state<_StateProbeState>(find.byType(_StateProbe));
    index.value = 1;
    await tester.pumpAndSettle();
    final secondState = tester.state<_StateProbeState>(
      find.byType(_StateProbe),
    );
    index.value = 2;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    count.value = 2;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('page-1'), findsOneWidget);
    expect(
      tester.state<_StateProbeState>(find.byType(_StateProbe)),
      same(secondState),
    );
    index.value = 0;
    await tester.pumpAndSettle();
    expect(
      tester.state<_StateProbeState>(find.byType(_StateProbe)),
      same(firstState),
    );
    count.value = 3;
    await tester.pump();
    expect(
      tester.state<_StateProbeState>(find.byType(_StateProbe)),
      same(firstState),
    );
    count.value = 0;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(_StateProbe), findsNothing);
  });

  testWidgets('lower indexes slide in from the left', (tester) async {
    final index = ValueNotifier<int>(2);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 3,
            itemBuilder: (_, i) => const [
              _StateProbe(label: 'first'),
              _StateProbe(label: 'second'),
              _StateProbe(label: 'third'),
            ][i],
          ),
        ),
      ),
    );

    index.value = 0;
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(_translationFor(tester, 'third').dx, greaterThan(0));
    expect(_translationFor(tester, 'first').dx, lessThan(0));
    expect(_paintOrder(tester).last, const ValueKey('app_indexed_page_0'));
    expect(find.text('second'), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'tab semantics and focus resume only after sliding on $platform',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final focus = [FocusNode(), FocusNode()];
        addTearDown(index.dispose);
        for (final node in focus) {
          addTearDown(node.dispose);
        }
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, page) => Focus(
                focusNode: focus[page],
                child: Column(
                  children: [
                    AppPageHeaderTransition(
                      child: Text('semantic-header-$page'),
                    ),
                    Expanded(
                      child: AppPageContentTransition(
                        child: Semantics(
                          container: true,
                          label: 'semantic-content-$page',
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(find.semantics.byLabel('semantic-content-0'), findsOne);
        for (final next in [1, 0]) {
          index.value = next;
          await tester.pump();
          expect(find.semantics.byLabel(RegExp('semantic-')), findsNothing);
          expect(focus.every((node) => !node.canRequestFocus), isTrue);
          await tester.pump(const Duration(milliseconds: 150));
          expect(find.semantics.byLabel(RegExp('semantic-')), findsNothing);
          await tester.pumpAndSettle();
          expect(find.semantics.byLabel('semantic-content-$next'), findsOne);
          expect(
            find.semantics.byLabel('semantic-content-${1 - next}'),
            findsNothing,
          );
          focus[next].requestFocus();
          await tester.pump();
          expect(focus[next].hasFocus, isTrue);
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('inactive pages isolate layout, tickers, focus and semantics', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 2,
            itemBuilder: (_, i) => const [
              _StateProbe(label: 'first'),
              _StateProbe(label: 'second'),
            ][i],
          ),
        ),
      ),
    );

    index.value = 1;
    await tester.pumpAndSettle();
    final hidden = find.text('first', skipOffstage: false);
    expect(hidden, findsOneWidget);
    expect(
      tester
          .widgetList<Offstage>(
            find.ancestor(
              of: hidden,
              matching: find.byWidgetPredicate(
                (widget) => widget is Offstage,
                skipOffstage: false,
              ),
            ),
          )
          .any((widget) => widget.offstage),
      isTrue,
    );
    expect(TickerMode.valuesOf(tester.element(hidden)).enabled, isFalse);
    expect(
      tester
          .widgetList<ExcludeFocus>(
            find.ancestor(
              of: hidden,
              matching: find.byType(ExcludeFocus, skipOffstage: false),
            ),
          )
          .any((widget) => widget.excluding),
      isTrue,
    );
    expect(
      tester
          .widgetList<ExcludeSemantics>(
            find.ancestor(
              of: hidden,
              matching: find.byType(ExcludeSemantics, skipOffstage: false),
            ),
          )
          .any((widget) => widget.excluding),
      isTrue,
    );
    expect(
      tester
          .widgetList<IgnorePointer>(
            find.ancestor(
              of: hidden,
              matching: find.byType(IgnorePointer, skipOffstage: false),
            ),
          )
          .any((widget) => widget.ignoring),
      isTrue,
    );

    index.value = 0;
    await tester.pump();
    expect(TickerMode.valuesOf(tester.element(hidden)).enabled, isFalse);
    await tester.pumpAndSettle();
    expect(TickerMode.valuesOf(tester.element(hidden)).enabled, isTrue);
  });

  testWidgets('enabling reduced motion completes an active route transition', (
    tester,
  ) async {
    final reduced = ValueNotifier(false);
    addTearDown(reduced.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => ValueListenableBuilder<bool>(
          valueListenable: reduced,
          child: child,
          builder: (context, enabled, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: enabled),
            child: child!,
          ),
        ),
        home: const Scaffold(),
      ),
    );
    final state = navigator.currentState!;
    final route = buildAppPageRoute<void>(
      context: state.context,
      child: Scaffold(
        body: TextButton(
          onPressed: () {},
          child: const Text('Reduced motion detail'),
        ),
      ),
    );
    unawaited(state.push(route));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(route.animation!.value, inExclusiveRange(0, 1));

    reduced.value = true;
    await tester.pump();
    expect(route.animation!.status, AnimationStatus.completed);
    expect(route.reverseTransitionDuration, Duration.zero);
    await tester.pump();
    expect(find.text('Reduced motion detail').hitTestable(), findsOneWidget);

    reduced.value = false;
    await tester.pump();
    state.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(route.animation!.status, AnimationStatus.reverse);
    reduced.value = true;
    await tester.pump();
    await tester.pump();
    expect(find.text('Reduced motion detail'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('routes opened with reduced motion restore their pop duration', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final reduced = ValueNotifier(true);
    addTearDown(reduced.dispose);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => ValueListenableBuilder<bool>(
          valueListenable: reduced,
          child: child,
          builder: (context, enabled, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: enabled),
            child: child!,
          ),
        ),
        home: const Scaffold(),
      ),
    );
    final state = navigator.currentState!;
    for (final bedtime in [false, true]) {
      reduced.value = true;
      await tester.pump();
      final route = bedtime
          ? buildBedtimeCanvasRoute(
              context: state.context,
              child: const Scaffold(),
            )
          : buildAppPageRoute<void>(
              context: state.context,
              child: const Scaffold(),
              reverseDuration: kAppMotionFast,
            );
      expect(route.transitionDuration, Duration.zero);
      unawaited(state.push(route));
      await tester.pumpAndSettle();
      reduced.value = false;
      await tester.pump();
      expect(
        route.reverseTransitionDuration,
        bedtime ? kAppMotionSlow : kAppMotionFast,
      );
      state.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(route.animation!.status, AnimationStatus.reverse);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('reduced motion makes routes, expansion and tabs immediate', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    var completed = false;
    late PageRoute<void> route;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              route = buildAppPageRoute<void>(
                context: context,
                child: const SizedBox(),
              );
              expect(
                appExpansionAnimationStyle(context),
                AnimationStyle.noAnimation,
              );
              return Scaffold(
                body: AppFadeThroughIndexedStack.lazy(
                  indexListenable: index,
                  onTransitionCompleted: (_) => completed = true,
                  itemCount: 2,
                  itemBuilder: (_, i) => const [
                    _StateProbe(label: 'first'),
                    _StateProbe(label: 'second'),
                  ][i],
                ),
              );
            },
          ),
        ),
      ),
    );

    index.value = 1;
    await tester.pump();

    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    expect(completed, isTrue);
    expect(find.text('second'), findsOneWidget);
  });

  group('AppRollingNumber', () {
    testWidgets('rolls upwards when number increments', (tester) async {
      final numberNotifier = ValueNotifier<int>(1);
      addTearDown(numberNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: numberNotifier,
              builder: (context, value, _) => AppRollingNumber(number: value),
            ),
          ),
        ),
      );

      expect(find.text('1'), findsOneWidget);

      numberNotifier.value = 2;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);

      final translations1 = tester
          .widgetList<FractionalTranslation>(
            find.ancestor(
              of: find.text('1'),
              matching: find.byType(FractionalTranslation),
            ),
          )
          .map((w) => w.translation)
          .toList();
      final translations2 = tester
          .widgetList<FractionalTranslation>(
            find.ancestor(
              of: find.text('2'),
              matching: find.byType(FractionalTranslation),
            ),
          )
          .map((w) => w.translation)
          .toList();

      expect(translations1.any((t) => t.dy < 0), isTrue); // outgoing moves up
      expect(
        translations2.any((t) => t.dy > 0),
        isTrue,
      ); // incoming from bottom

      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsNothing);
    });

    testWidgets('rolls downwards when number decrements', (tester) async {
      final numberNotifier = ValueNotifier<int>(5);
      addTearDown(numberNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: numberNotifier,
              builder: (context, value, _) => AppRollingNumber(number: value),
            ),
          ),
        ),
      );

      expect(find.text('5'), findsOneWidget);

      numberNotifier.value = 4;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('5'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      final translations5 = tester
          .widgetList<FractionalTranslation>(
            find.ancestor(
              of: find.text('5'),
              matching: find.byType(FractionalTranslation),
            ),
          )
          .map((w) => w.translation)
          .toList();
      final translations4 = tester
          .widgetList<FractionalTranslation>(
            find.ancestor(
              of: find.text('4'),
              matching: find.byType(FractionalTranslation),
            ),
          )
          .map((w) => w.translation)
          .toList();

      expect(translations5.any((t) => t.dy > 0), isTrue); // outgoing moves down
      expect(translations4.any((t) => t.dy < 0), isTrue); // incoming from top

      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
      expect(find.text('5'), findsNothing);
    });

    testWidgets('reduced motion updates number immediately', (tester) async {
      final numberNotifier = ValueNotifier<int>(1);
      addTearDown(numberNotifier.dispose);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<int>(
                valueListenable: numberNotifier,
                builder: (context, value, _) => AppRollingNumber(number: value),
              ),
            ),
          ),
        ),
      );

      expect(find.text('1'), findsOneWidget);

      numberNotifier.value = 2;
      await tester.pump();

      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(AppRollingNumber),
          matching: find.byType(FractionalTranslation),
        ),
        findsNothing,
      );
    });
  });

  group('AppPressScale', () {
    for (final kind in [ui.PointerDeviceKind.touch, ui.PointerDeviceKind.mouse]) {
      testWidgets('button keeps its tap target throughout a $kind press', (
        tester,
      ) async {
        var presses = 0;
        const buttonKey = ValueKey('press_scale_button');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: AppPressScale(
                  pressedScale: 0.90,
                  child: IconButton(
                    key: buttonKey,
                    onPressed: () => presses++,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                ),
              ),
            ),
          ),
        );

        final button = find.byKey(buttonKey);
        final target = tester.getRect(button);
        final originalElement = tester.element(button);
        final gesture = await tester.startGesture(target.center, kind: kind);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 85));
        expect(tester.element(button), same(originalElement));
        if (Theme.of(tester.element(button)).platform ==
            TargetPlatform.windows) {
          expect(tester.getRect(button), target);
          expect(
            find.descendant(
              of: find.byType(AppPressScale),
              matching: find.byWidgetPredicate(
                (widget) => widget is Transform && !widget.transformHitTests,
              ),
            ),
            findsNothing,
          );
        }
        final edge = Offset(target.center.dx, target.top + 1);
        expect(
          tester.hitTestOnBinding(edge).path.any(
            (entry) => identical(entry.target, tester.renderObject(button)),
          ),
          isTrue,
        );
        await gesture.up();
        expect(presses, 1);

        // A second tap can arrive while the button is still springing back.
        await tester.tapAt(edge, kind: kind);
        expect(presses, 2);
        await tester.pumpAndSettle();
        expect(tester.element(button), same(originalElement));
      }, variant: kBothPlatforms);
    }

    testWidgets('scales down on press and springs back on release', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: AppPressScale(
                pressedScale: 0.90,
                child: SizedBox(
                  key: ValueKey('press_target'),
                  width: 80,
                  height: 44,
                  child: ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );

      final target = find.byKey(const ValueKey('press_target'));
      final gesture = await tester.startGesture(tester.getCenter(target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 85));

      final pressedTransform = tester.widget<Transform>(
        find.ancestor(of: target, matching: find.byType(Transform)).first,
      );
      expect(pressedTransform.transform.entry(0, 0), closeTo(0.90, 0.01));

      await gesture.up();
      await tester.pumpAndSettle();

      expect(
        tester.widget<Transform>(find.ancestor(
          of: target,
          matching: find.byType(Transform),
        ).first).transform.entry(0, 0),
        1,
      );
    });

    testWidgets('cancels press scale when pointer drags past threshold', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: AppPressScale(
                pressedScale: 0.90,
                child: SizedBox(
                  key: ValueKey('drag_target'),
                  width: 80,
                  height: 44,
                  child: ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );

      final target = find.byKey(const ValueKey('drag_target'));
      final gesture = await tester.startGesture(tester.getCenter(target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 85));
      expect(
        find.ancestor(of: target, matching: find.byType(Transform)),
        findsOneWidget,
      );

      await gesture.moveBy(const Offset(0, 24));
      await tester.pumpAndSettle();

      expect(
        tester.widget<Transform>(find.ancestor(
          of: target,
          matching: find.byType(Transform),
        ).first).transform.entry(0, 0),
        1,
      );
      await gesture.up();
    });

    testWidgets('skips scaling when disabled or reduced motion is enabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  AppPressScale(
                    pressedScale: 0.90,
                    child: SizedBox(
                      key: ValueKey('reduced_target'),
                      width: 60,
                      height: 36,
                      child: ColoredBox(color: Colors.blue),
                    ),
                  ),
                  AppPressScale(
                    enabled: false,
                    pressedScale: 0.90,
                    child: SizedBox(
                      key: ValueKey('disabled_target'),
                      width: 60,
                      height: 36,
                      child: ColoredBox(color: Colors.blue),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      for (final key in const [
        ValueKey('reduced_target'),
        ValueKey('disabled_target'),
      ]) {
        final target = find.byKey(key);
        final gesture = await tester.startGesture(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester.widget<Transform>(find.ancestor(
            of: target,
            matching: find.byType(Transform),
          ).first).transform.entry(0, 0),
          1,
        );
        await gesture.up();
      }
    });
  });

  group('SliverHorizontalSlideSwitcher', () {
    testWidgets(
      'positions incoming/outgoing slivers by direction and routes hits only to incoming',
      (tester) async {
        final controller = AnimationController(
          vsync: const TestVSync(),
          duration: const Duration(milliseconds: 240),
          value: 0.25,
        );
        addTearDown(controller.dispose);
        var incomingTapped = 0;
        var outgoingTapped = 0;

        Widget buildHarness(int direction) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                height: 200,
                child: CustomScrollView(
                  slivers: [
                    SliverHorizontalSlideSwitcher(
                      progress: controller,
                      direction: direction,
                      currentKey: const ValueKey('incoming'),
                      currentSliver: SliverToBoxAdapter(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => incomingTapped++,
                          child: const SizedBox(
                            height: 48,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text('incoming_row'),
                            ),
                          ),
                        ),
                      ),
                      outgoingKey: const ValueKey('outgoing'),
                      outgoingSliver: SliverToBoxAdapter(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => outgoingTapped++,
                          child: const SizedBox(
                            height: 48,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text('outgoing_row'),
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

        await tester.pumpWidget(buildHarness(1));
        final containerLeft = tester.getTopLeft(find.byType(CustomScrollView)).dx;
        expect(
          tester.getTopLeft(find.text('incoming_row')).dx - containerLeft,
          closeTo(300, 0.01),
        );
        expect(
          tester.getTopLeft(find.text('outgoing_row')).dx - containerLeft,
          closeTo(-100, 0.01),
        );

        // Tapping where outgoing is still partially visible must not hit outgoing.
        await tester.tapAt(
          Offset(containerLeft + 20, tester.getCenter(find.text('outgoing_row')).dy),
        );
        await tester.pump();
        expect(outgoingTapped, 0);

        // Tapping inside the translated incoming sliver hits incoming.
        await tester.tapAt(
          Offset(
            containerLeft + 320,
            tester.getCenter(find.text('incoming_row')).dy,
          ),
        );
        await tester.pump();
        expect(incomingTapped, 1);

        // Negative direction reverses positions (incoming enters from left -> right).
        await tester.pumpWidget(buildHarness(-1));
        expect(
          tester.getTopLeft(find.text('incoming_row')).dx - containerLeft,
          closeTo(-300, 0.01),
        );
        expect(
          tester.getTopLeft(find.text('outgoing_row')).dx - containerLeft,
          closeTo(100, 0.01),
        );
      },
    );
  });

  group('AppFadeThroughIndexedStack horizontal swipe', () {
    testWidgets('idle prepares one hidden neighbor per frame before a swipe', (
      tester,
    ) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      final interaction = Object();
      final index = ValueNotifier(1);
      addTearDown(index.dispose);
      final built = <int>[];
      final laidOut = <int>[];
      coordinator.beginInteraction(interaction);
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 4,
            prepareAdjacentPages: true,
            onIndexSelected: (next) => index.value = next,
            itemBuilder: (_, page) {
              built.add(page);
              return LayoutBuilder(
                builder: (_, constraints) {
                  laidOut.add(page);
                  return Text('idle-neighbor-$page');
                },
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(built, [1]);
      coordinator.cancelInteraction(interaction);
      await tester.pump();
      expect(built, [1, 2]);
      expect(laidOut, contains(2));
      expect(find.text('idle-neighbor-2'), findsNothing);
      await tester.pumpAndSettle();
      expect(built, [1, 2, 0]);
      expect(laidOut, contains(0));
      expect(find.text('idle-neighbor-0'), findsNothing);
      expect(find.text('idle-neighbor-3', skipOffstage: false), findsNothing);

      final preparedLayouts = laidOut.where((page) => page == 2).length;
      final gesture = await tester.startGesture(const Offset(500, 300));
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      expect(_pageFractionDx(tester, 'idle-neighbor-2'), closeTo(0.8, 0.01));
      expect(built, [1, 2, 0]);
      expect(laidOut.where((page) => page == 2), hasLength(preparedLayouts));
      await gesture.cancel();
      await tester.pumpAndSettle();
    });

    testWidgets('main navigation prepares a farther tab only during idle', (
      tester,
    ) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      final interaction = Object();
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      final built = <int>[];
      coordinator.beginInteraction(interaction);
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 4,
            prepareAdjacentPages: true,
            prepareUnvisitedPages: true,
            onIndexSelected: (next) => index.value = next,
            itemBuilder: (_, page) {
              built.add(page);
              return Text('idle-page-$page');
            },
          ),
        ),
      );
      expect(built, [0]);
      coordinator.cancelInteraction(interaction);
      await tester.pump();
      expect(built, [0, 1]);
      await tester.pumpAndSettle();
      expect(built, [0, 1, 2, 3]);
      expect(find.text('idle-page-3'), findsNothing);
      index.value = 3;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_pageFractionDx(tester, 'idle-page-3'), lessThan(1));
      expect(built, [0, 1, 2, 3]);
      await tester.pumpAndSettle();
    });

    testWidgets('a cold swipe prepares its destination before revealing it', (
      tester,
    ) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      addTearDown(coordinator.resetForTest);
      final interaction = Object();
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      coordinator.beginInteraction(interaction);
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 2,
            prepareAdjacentPages: true,
            onIndexSelected: (next) => index.value = next,
            itemBuilder: (_, page) => Text('cold-neighbor-$page'),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(500, 300));
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      expect(_pageFractionDx(tester, 'cold-neighbor-1'), 1);
      await tester.pump();
      expect(_pageFractionDx(tester, 'cold-neighbor-1'), closeTo(0.8, 0.01));
      await gesture.cancel();
      coordinator.cancelInteraction(interaction);
      await tester.pumpAndSettle();
      expect(index.value, 0);
    });

    testWidgets('a cold swipe released before layout still changes page', (
      tester,
    ) async {
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppFadeThroughIndexedStack.lazy(
            indexListenable: index,
            itemCount: 2,
            onIndexSelected: (next) => index.value = next,
            itemBuilder: (_, page) => Text('cold-release-$page'),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(640, 300));
      await gesture.moveBy(const Offset(-360, 0));
      await gesture.up();
      expect(index.value, 1);
      await tester.pump();
      expect(_pageFractionDx(tester, 'cold-release-1'), 1);
      await tester.pumpAndSettle();
      expect(find.text('cold-release-1'), findsOneWidget);
      expect(_pageFractionDx(tester, 'cold-release-1'), 0);
    });

    for (final reducedMotion in [false, true]) {
      testWidgets('cancelling a committed-distance drag keeps the current page '
          '(reduced motion: $reducedMotion)', (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reducedMotion),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400,
                  height: 600,
                  child: AppFadeThroughIndexedStack.lazy(
                    indexListenable: index,
                    itemCount: 2,
                    onIndexSelected: (next) => index.value = next,
                    itemBuilder: (_, page) => Center(child: Text('page $page')),
                  ),
                ),
              ),
            ),
          ),
        );

        final drag = await tester.startGesture(const Offset(320, 300));
        await drag.moveBy(const Offset(-190, 0));
        await tester.pump();
        await drag.cancel();
        await tester.pumpAndSettle();

        expect(index.value, 0);
        expect(find.text('page 0'), findsOneWidget);
        expect(find.text('page 1'), findsNothing);
        expect(
          UiInteractionCoordinator.instance.navigationAllowed.value,
          isTrue,
        );
      });
    }

    testWidgets('selecting the page being dragged in completes navigation', (
      tester,
    ) async {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      final completed = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 600,
              child: AppFadeThroughIndexedStack.lazy(
                indexListenable: index,
                itemCount: 2,
                onIndexSelected: (next) => index.value = next,
                onTransitionCompleted: completed.add,
                itemBuilder: (_, page) => Center(child: Text('page $page')),
              ),
            ),
          ),
        ),
      );

      final drag = await tester.startGesture(const Offset(320, 300));
      await drag.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(find.text('page 1'), findsOneWidget);
      expect(
        UiInteractionCoordinator.instance.navigationAllowed.value,
        isFalse,
      );

      index.value = 1;
      await drag.up();
      await tester.pumpAndSettle();

      expect(find.text('page 0'), findsNothing);
      expect(find.text('page 1'), findsOneWidget);
      expect(completed, [1]);
      expect(UiInteractionCoordinator.instance.navigationAllowed.value, isTrue);
    });

    testWidgets(
      'supports interactive horizontal swipe with live drag tracking, snap, flick, and reversal',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final dragPositions = <double?>[];
        addTearDown(index.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400,
                height: 600,
                child: AppFadeThroughIndexedStack.lazy(
                  indexListenable: index,
                  itemCount: 3,
                  separateHeader: true,
                  onIndexSelected: (next) => index.value = next,
                  onDragPositionChanged: dragPositions.add,
                  itemBuilder: (_, page) => Column(
                    children: [
                      AppPageHeaderTransition(
                        child: Text('swipe_header_$page'),
                      ),
                      Expanded(
                        child: AppPageContentTransition(
                          child: SizedBox.expand(
                            child: Center(child: Text('swipe_body_$page')),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // Partial drag (< 35%) tracks live position, crossfades headers, and snaps back.
        final gesture1 = await tester.startGesture(const Offset(320, 300));
        await gesture1.moveBy(const Offset(-30, 0));
        await tester.pump();
        await gesture1.moveBy(const Offset(-70, 0));
        await tester.pump();

        expect(index.value, 0);
        expect(dragPositions.last, closeTo(0.25, 0.03));
        expect(_pageFractionDx(tester, 'swipe_body_0'), closeTo(-0.25, 0.02));
        expect(_pageFractionDx(tester, 'swipe_body_1'), closeTo(0.75, 0.02));
        expect(
          _effectiveOpacity(tester, find.text('swipe_header_0')),
          closeTo(0.75, 0.05),
        );
        expect(
          _effectiveOpacity(tester, find.text('swipe_header_1')),
          closeTo(0.25, 0.05),
        );

        await gesture1.up();
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(dragPositions.last, isNull);
        expect(_pageFractionDx(tester, 'swipe_body_0'), closeTo(0, 0.01));

        // Drag > 35% commits forward (0 -> 1).
        dragPositions.clear();
        await tester.drag(
          find.byType(AppFadeThroughIndexedStack),
          const Offset(-200, 0),
        );
        expect(index.value, 1);
        expect(dragPositions.last, isNull);
        await tester.pumpAndSettle();
        expect(find.text('swipe_body_1'), findsOneWidget);
        expect(_pageFractionDx(tester, 'swipe_body_1'), closeTo(0, 0.01));

        // Fast flick (< 35% travel) commits forward (1 -> 2).
        await tester.fling(
          find.byType(AppFadeThroughIndexedStack),
          const Offset(-80, 0),
          1400,
        );
        expect(index.value, 2);
        await tester.pumpAndSettle();
        expect(find.text('swipe_body_2'), findsOneWidget);

        // Reset to middle page 1 and reverse direction across center mid-drag (1 -> 0).
        index.value = 1;
        await tester.pumpAndSettle();
        dragPositions.clear();
        final gesture2 = await tester.startGesture(const Offset(200, 300));
        await gesture2.moveBy(const Offset(-120, 0));
        await tester.pump();
        expect(dragPositions.last!, greaterThan(1.1));
        expect(_pageFractionDx(tester, 'swipe_body_2'), lessThan(1.0));

        await gesture2.moveBy(const Offset(280, 0));
        await tester.pump();
        expect(dragPositions.last!, lessThan(0.8));
        expect(_pageFractionDx(tester, 'swipe_body_0'), closeTo(-0.6, 0.02));

        await gesture2.up();
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(dragPositions.last, isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a fast swipe accepts taps on the first settled frame',
      (tester) async {
        final index = ValueNotifier(0);
        final completed = <int>[];
        var taps = 0;
        addTearDown(index.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 2,
              onIndexSelected: (page) => index.value = page,
              onTransitionCompleted: completed.add,
              itemBuilder: (_, page) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: SizedBox.expand(key: ValueKey('fast-swipe-$page')),
              ),
            ),
          ),
        );

        // Release near the far edge with enough speed for the spring to cross it.
        final gesture = await tester.createGesture();
        await gesture.down(const Offset(780, 320));
        for (var step = 1; step <= 7; step++) {
          await gesture.moveTo(
            Offset(780 - step * 100.0, 320),
            timeStamp: Duration(milliseconds: step * 20),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await gesture.moveTo(
          const Offset(20, 320),
          timeStamp: const Duration(milliseconds: 152),
        );
        await tester.pump(const Duration(milliseconds: 12));
        final destination = find.byKey(const ValueKey('fast-swipe-1'));
        expect(tester.getTopLeft(destination).dx, closeTo(40, 1));
        await gesture.up(timeStamp: const Duration(milliseconds: 156));
        expect(index.value, 1);

        await tester.pump();
        for (var frame = 0; frame < 5; frame++) {
          if (tester.getTopLeft(destination).dx.abs() <= 0.001) break;
          await tester.pump(const Duration(milliseconds: 8));
        }
        expect(tester.getTopLeft(destination).dx, closeTo(0, 0.001));
        expect(completed, [1]);
        await tester.tapAt(const Offset(400, 320));
        expect(taps, 1);
        await tester.pumpAndSettle();
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'clamps drag position and applies damped rubber band at page boundaries',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final dragPositions = <double?>[];
        addTearDown(index.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400,
                height: 600,
                child: AppFadeThroughIndexedStack.lazy(
                  indexListenable: index,
                  itemCount: 3,
                  onIndexSelected: (next) => index.value = next,
                  onDragPositionChanged: dragPositions.add,
                  itemBuilder: (_, page) => Center(child: Text('edge_$page')),
                ),
              ),
            ),
          ),
        );

        // Overscroll past leading boundary (index 0).
        final leadingGesture = await tester.startGesture(const Offset(100, 300));
        await leadingGesture.moveBy(const Offset(200, 0));
        await tester.pump();
        final leadingDx = _pageFractionDx(tester, 'edge_0');
        expect(leadingDx, greaterThan(0));
        expect(leadingDx, lessThanOrEqualTo(0.16));
        expect(dragPositions.whereType<double>(), everyElement(0.0));
        await leadingGesture.up();
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(_pageFractionDx(tester, 'edge_0'), closeTo(0, 0.01));

        // Overscroll past trailing boundary (index 2).
        index.value = 2;
        await tester.pumpAndSettle();
        dragPositions.clear();
        final trailingGesture = await tester.startGesture(const Offset(300, 300));
        await trailingGesture.moveBy(const Offset(-200, 0));
        await tester.pump();
        final trailingDx = _pageFractionDx(tester, 'edge_2');
        expect(trailingDx, lessThan(0));
        expect(trailingDx, greaterThanOrEqualTo(-0.16));
        expect(dragPositions.whereType<double>(), everyElement(2.0));
        await trailingGesture.up();
        await tester.pumpAndSettle();
        expect(index.value, 2);
        expect(_pageFractionDx(tester, 'edge_2'), closeTo(0, 0.01));
      },
    );

    testWidgets(
      'yields to vertical scrolling, child horizontal scrollables, and ignores mouse drags',
      (tester) async {
        final index = ValueNotifier<int>(0);
        final verticalController = ScrollController();
        final horizontalController = ScrollController();
        final dragPositions = <double?>[];
        addTearDown(() {
          index.dispose();
          verticalController.dispose();
          horizontalController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400,
                height: 600,
                child: AppFadeThroughIndexedStack.lazy(
                  indexListenable: index,
                  itemCount: 2,
                  onIndexSelected: (next) => index.value = next,
                  onDragPositionChanged: dragPositions.add,
                  itemBuilder: (_, page) => page == 0
                      ? ListView(
                          controller: verticalController,
                          children: [
                            SizedBox(
                              height: 120,
                              child: ListView(
                                key: const ValueKey('child_horizontal_list'),
                                controller: horizontalController,
                                scrollDirection: Axis.horizontal,
                                children: List<Widget>.generate(
                                  6,
                                  (item) => SizedBox(
                                    width: 180,
                                    child: Center(child: Text('h_$item')),
                                  ),
                                ),
                              ),
                            ),
                            ...List<Widget>.generate(
                              12,
                              (item) => SizedBox(
                                height: 100,
                                child: Center(child: Text('v_$item')),
                              ),
                            ),
                          ],
                        )
                      : const Center(child: Text('page_1')),
                ),
              ),
            ),
          ),
        );

        // Horizontal drag inside a child horizontal scrollable moves child, not page.
        await tester.drag(
          find.byKey(const ValueKey('child_horizontal_list')),
          const Offset(-200, 0),
        );
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(dragPositions, isEmpty);
        expect(horizontalController.offset, greaterThan(100));

        // Vertical drag scrolls the list without triggering horizontal page swipe.
        await tester.drag(find.byType(ListView).first, const Offset(-10, -240));
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(dragPositions, isEmpty);
        expect(verticalController.offset, greaterThan(100));

        // Desktop mouse drag must not switch pages.
        final mouseGesture = await tester.startGesture(
          const Offset(320, 420),
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouseGesture.moveBy(const Offset(-240, 0));
        await mouseGesture.up();
        await tester.pumpAndSettle();
        expect(index.value, 0);
        expect(dragPositions, isEmpty);
      },
    );

    testWidgets(
      'supports horizontal swipe commit when disableAnimations is true',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              home: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 400,
                  height: 600,
                  child: AppFadeThroughIndexedStack.lazy(
                    indexListenable: index,
                    itemCount: 2,
                    onIndexSelected: (next) => index.value = next,
                    itemBuilder: (_, page) => Center(child: Text('rm_$page')),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.drag(
          find.byType(AppFadeThroughIndexedStack),
          const Offset(-200, 0),
        );
        await tester.pump();
        expect(index.value, 1);
        expect(find.text('rm_1'), findsOneWidget);
      },
    );

    testWidgets(
      'edge-swipe back stops user gesture cleanly when animations disable or route pops mid-drag',
      (tester) async {
        for (final mode in ['disable_animations', 'programmatic_pop']) {
          final coordinator = UiInteractionCoordinator(idleDelay: Duration.zero);
          final observer = UiInteractionNavigatorObserver(
            coordinator: coordinator,
          );
          final navigatorKey = GlobalKey<NavigatorState>();
          var disableAnimations = false;
          late StateSetter updateApp;

          await tester.pumpWidget(
            StatefulBuilder(
              builder: (context, setState) {
                updateApp = setState;
                return MaterialApp(
                  navigatorKey: navigatorKey,
                  navigatorObservers: [observer],
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(disableAnimations: disableAnimations),
                    child: child!,
                  ),
                  home: const Scaffold(body: Center(child: Text('home'))),
                );
              },
            ),
          );

          final route = buildAppPageRoute<void>(
            context: navigatorKey.currentContext!,
            child: const Scaffold(body: Center(child: Text('detail'))),
          );
          unawaited(navigatorKey.currentState!.push(route));
          await tester.pumpAndSettle();

          final gesture = await tester.startGesture(const Offset(8, 240));
          await gesture.moveBy(const Offset(60, 0));
          await tester.pump();
          expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
          expect(coordinator.isInteracting, isTrue);

          if (mode == 'disable_animations') {
            updateApp(() => disableAnimations = true);
            await tester.pumpAndSettle();
          } else {
            navigatorKey.currentState!.removeRoute(route);
            await tester.pumpAndSettle();
          }

          await gesture.cancel();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
          expect(coordinator.isInteracting, isFalse);
          expect(coordinator.navigationAllowed.value, isTrue);

          observer.resetForTest();
          coordinator.dispose();
        }
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'AppFadeThroughIndexedStack switching immediately during didChangeDependencies defers notifications cleanly',
      (tester) async {
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.resetForTest();
        addTearDown(coordinator.resetForTest);
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final dragPosition = ValueNotifier<double?>(null);
        addTearDown(dragPosition.dispose);
        final completed = <int>[];
        var tickerEnabled = true;
        late StateSetter updateHost;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                updateHost = setState;
                return Column(
                  children: [
                    ValueListenableBuilder<double?>(
                      valueListenable: dragPosition,
                      builder: (_, value, _) => Text('drag:$value'),
                    ),
                    Expanded(
                      child: TickerMode(
                        enabled: tickerEnabled,
                        child: AppFadeThroughIndexedStack.lazy(
                          indexListenable: index,
                          itemCount: 2,
                          onDragPositionChanged: (value) {
                            dragPosition.value = value;
                          },
                          onTransitionCompleted: completed.add,
                          itemBuilder: (_, page) =>
                              Center(child: Text('tab_$page')),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        index.value = 1;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));

        updateHost(() => tickerEnabled = false);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(completed, contains(1));
        await tester.pumpAndSettle();
        expect(coordinator.navigationAllowed.value, isTrue);
      },
    );

    testWidgets(
      'PlaceholderContentTransition same-frame round-trip does not lock UiInteractionCoordinator',
      (tester) async {
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.resetForTest();
        addTearDown(coordinator.resetForTest);
        var showPlaceholder = true;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return PlaceholderContentTransition(
                  showPlaceholder: showPlaceholder,
                  placeholder: const Text('placeholder'),
                  content: const Text('content'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(coordinator.isInteracting, isFalse);

        // Frame 1: flip true -> false so didUpdateWidget runs _prepareFade()
        // and its post-frame callback begins the interaction while
        // controller.value is still 0.0 (no animation time elapsed yet).
        setHostState(() => showPlaceholder = false);
        await tester.pump();
        expect(coordinator.isVisualUpdateDeferred, isTrue);

        // Flip back to true before the forward animation advances past 0.0.
        setHostState(() => showPlaceholder = true);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(coordinator.isInteracting, isFalse);
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        expect(find.text('placeholder'), findsOneWidget);
        expect(find.text('content'), findsNothing);
      },
    );

    testWidgets(
      'AnimatedTreeReveal preserves child state across reveal, collapse, and reduced motion',
      (tester) async {
        var visible = true;
        var reducedMotion = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return MediaQuery(
                  data: MediaQueryData(disableAnimations: reducedMotion),
                  child: AnimatedTreeReveal(
                    visible: visible,
                    animateInitial: true,
                    child: const _StateProbe(label: 'tree-child'),
                  ),
                );
              },
            ),
          ),
        );
        final initialState = tester.state(find.byType(_StateProbe));

        // Finish initial reveal animation (0 -> 1).
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(_StateProbe)), same(initialState));

        // Collapse (1 -> 0) and settle at collapsed state.
        setHostState(() => visible = false);
        await tester.pump();
        await tester.pump(kAppFadeDuration ~/ 2);
        expect(tester.state(find.byType(_StateProbe)), same(initialState));
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(_StateProbe)), same(initialState));

        // Expand again (0 -> 1) and settle.
        setHostState(() => visible = true);
        await tester.pump();
        await tester.pump(kAppFadeDuration ~/ 2);
        expect(tester.state(find.byType(_StateProbe)), same(initialState));
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(_StateProbe)), same(initialState));

        // Toggle reduced motion without losing child state.
        setHostState(() => reducedMotion = true);
        await tester.pump();
        expect(tester.state(find.byType(_StateProbe)), same(initialState));
        setHostState(() => reducedMotion = false);
        await tester.pump();
        expect(tester.state(find.byType(_StateProbe)), same(initialState));
      },
    );

    testWidgets(
      'edge-swipe back tracks finger 1:1 linearly and ignores leftward drags on the left edge',
      (tester) async {
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.resetForTest();
        addTearDown(coordinator.resetForTest);
        final observer = UiInteractionNavigatorObserver(
          coordinator: coordinator,
        );
        final navigatorKey = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: [observer],
            home: const Scaffold(body: Center(child: Text('root-page'))),
          ),
        );
        await tester.pumpAndSettle();

        final route = buildAppPageRoute<void>(
          context: navigatorKey.currentContext!,
          child: const Scaffold(body: Center(child: Text('detail-page'))),
        );
        unawaited(navigatorKey.currentState!.push(route));
        await tester.pumpAndSettle();

        final width = tester.getSize(find.byType(MaterialApp)).width;
        // Leftward drag starting within the left edge must not start interactive pop.
        final leftGesture = await tester.startGesture(const Offset(16, 200));
        await leftGesture.moveBy(const Offset(-40, 0));
        await tester.pump();
        expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
        expect(coordinator.navigationAllowed.value, isTrue);
        await leftGesture.up();
        await tester.pumpAndSettle();

        // Rightward drag tracks 1:1 linearly (not stuck near 1.5% under kAppSpringCurve).
        final rightGesture = await tester.startGesture(const Offset(8, 200));
        await rightGesture.moveBy(Offset(width * 0.35, 0));
        await tester.pump();
        final dx = _pageFractionDx(tester, 'detail-page');
        expect(dx, greaterThan(0.25));
        expect(dx, lessThan(0.45));
        await rightGesture.up();
        await tester.pumpAndSettle();
        expect(find.text('detail-page'), findsNothing);
        expect(coordinator.navigationAllowed.value, isTrue);
      },
      variant: kAndroidPlatform,
    );
  });

  group('Composited transition performance', () {
    testWidgets(
      'page push and pop slide ticks do not rebuild or repaint page content',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        var homePaints = 0;
        var detailPaints = 0;
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            theme: ThemeData(
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(),
                },
              ),
            ),
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  AppPageContentTransition(
                    child: CustomPaint(
                      painter: _CountingPainter(() => homePaints++),
                    ),
                  ),
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 56,
                    child: AppPageHeaderTransition(child: Text('home-header')),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final route = buildAppPageRoute<void>(
          context: navigatorKey.currentContext!,
          child: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                AppPageContentTransition(
                  child: CustomPaint(
                    painter: _CountingPainter(() => detailPaints++),
                  ),
                ),
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 56,
                  child: AppPageHeaderTransition(child: Text('detail-header')),
                ),
              ],
            ),
          ),
        );
        unawaited(navigatorKey.currentState!.push(route));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));

        final homePaintsBefore = homePaints;
        final detailPaintsBefore = detailPaints;
        var slideRebuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is AppSlideTransition ||
              element.widget is SlideTransition ||
              element.widget is Transform) {
            slideRebuilds++;
          }
        };
        try {
          for (var frame = 0; frame < 6; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(slideRebuilds, 0);
          expect(homePaints, homePaintsBefore);
          expect(detailPaints, detailPaintsBefore);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        await tester.pumpAndSettle();

        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        final homePopBefore = homePaints;
        final detailPopBefore = detailPaints;
        slideRebuilds = 0;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is AppSlideTransition ||
              element.widget is SlideTransition ||
              element.widget is Transform) {
            slideRebuilds++;
          }
        };
        try {
          for (var frame = 0; frame < 6; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(slideRebuilds, 0);
          expect(homePaints, homePopBefore);
          expect(detailPaints, detailPopBefore);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        await tester.pumpAndSettle();
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'indexed stack tab switch ticks do not repaint page bodies',
      (tester) async {
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final paints = <int>[0, 0];
        await tester.pumpWidget(
          MaterialApp(
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: index,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (_, page) => Stack(
                fit: StackFit.expand,
                children: [
                  AppPageContentTransition(
                    child: CustomPaint(
                      painter: _CountingPainter(() => paints[page]++),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 56,
                    child: AppPageHeaderTransition(
                      child: Text('tab-header-$page'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        index.value = 1;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));

        final before = List<int>.of(paints);
        for (var frame = 0; frame < 6; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(paints, before);
        await tester.pumpAndSettle();
      },
      variant: kBothPlatforms,
    );
  });
}

class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.blue);
  }

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}

Offset _paintedSlideFraction(WidgetTester tester, Element element) {
  final renderObject = element.renderObject;
  if (renderObject is RenderBox && renderObject.hasSize) {
    final layer = renderObject.debugLayer;
    if (layer is TransformLayer && layer.transform != null) {
      final storage = layer.transform!.storage;
      final width = renderObject.size.width;
      final height = renderObject.size.height;
      return Offset(
        width > 0 ? storage[12] / width : 0.0,
        height > 0 ? storage[13] / height : 0.0,
      );
    }
  }
  return (element.widget as AppSlideTransition).position.value;
}

Offset _translationFor(WidgetTester tester, String label) {
  final finder = find.ancestor(
    of: find.text(label),
    matching: find.byType(AppSlideTransition),
  );
  return tester
      .elementList(finder)
      .map((element) => _paintedSlideFraction(tester, element))
      .firstWhere((translation) => translation.dx.abs() > 0.001);
}

double _pageFractionDx(WidgetTester tester, String label) {
  return tester
      .elementList(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(AppSlideTransition),
        ),
      )
      .fold(
        0.0,
        (sum, element) => sum + _paintedSlideFraction(tester, element).dx,
      );
}

double _effectiveOpacity(WidgetTester tester, Finder child) {
  return tester
      .widgetList<Widget>(
        find.ancestor(
          of: child,
          matching: find.byWidgetPredicate(
            (widget) => widget is Opacity || widget is FadeTransition,
          ),
        ),
      )
      .fold(1.0, (value, widget) {
        final opacity = widget is Opacity
            ? widget.opacity
            : (widget as FadeTransition).opacity.value;
        return value * opacity;
      });
}

double _opacityFor(WidgetTester tester, String label) {
  return tester
      .widgetList<Opacity>(
        find.ancestor(of: find.text(label), matching: find.byType(Opacity)),
      )
      .fold(1.0, (opacity, widget) => opacity * widget.opacity);
}

List<Key?> _paintOrder(WidgetTester tester) {
  final stack = tester
      .widgetList<Stack>(
        find.descendant(
          of: find.byType(AppFadeThroughIndexedStack),
          matching: find.byType(Stack),
        ),
      )
      .firstWhere(
        (candidate) =>
            candidate.children.every((child) => child.key is ValueKey<String>),
      );
  return stack.children.map((child) => child.key).toList(growable: false);
}

class _AncestorReadProbe extends SingleChildRenderObjectWidget {
  const _AncestorReadProbe({required this.onRead, required super.child});

  final VoidCallback onRead;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _AncestorReadBox(onRead);
}

class _AncestorReadBox extends RenderProxyBox {
  _AncestorReadBox(this.onRead);

  final VoidCallback onRead;

  @override
  RenderObject? get parent {
    onRead();
    return super.parent;
  }
}
