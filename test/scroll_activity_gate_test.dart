import 'support/test_helpers.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(interaction.resetForTest);

  testWidgets(
    'fast scroll hysteresis ignores horizontal updates without rebuilding content',
    (tester) async {
      late BuildContext scope;
      var builds = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollActivityGate(
            child: Builder(
              builder: (context) {
                scope = context;
                builds++;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      FixedScrollMetrics metrics(
        double pixels, {
        AxisDirection direction = AxisDirection.down,
      }) => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 10000,
        pixels: pixels,
        viewportDimension: 100,
        axisDirection: direction,
        devicePixelRatio: 1,
      );
      void update(
        double pixels, {
        AxisDirection direction = AxisDirection.down,
      }) => ScrollUpdateNotification(
        metrics: metrics(pixels, direction: direction),
        context: scope,
        scrollDelta: 1,
      ).dispatch(scope);
      ScrollStartNotification(
        metrics: metrics(0),
        context: scope,
      ).dispatch(scope);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(5, direction: AxisDirection.right);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isFalse,
      );
      update(5);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(5.1);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      // A renewed fast fling cancels the slow-release window.
      update(30);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 30));
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      update(30.1);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isFalse,
      );
      expect(builds, 1);
      await tester.pumpWidget(const SizedBox());
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets(
    'layout scroll notifications defer UI updates until after the frame',
    (tester) async {
      final notificationPhases = <SchedulerPhase>[];
      final observedScrolling = <bool>[];
      ValueNotifier<bool>? scrollingNotifier;
      void recordNotification() =>
          notificationPhases.add(SchedulerBinding.instance.schedulerPhase);
      var interactionStartedDuringLayout = false;
      var notifiedDuringLayout = false;
      var clicks = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LayoutBuilder(
            builder: (context, constraints) => ScrollActivityGate(
              child: Builder(
                builder: (context) {
                  observedScrolling.add(
                    ScrollActivityGate.isScrollingOf(context),
                  );
                  if (scrollingNotifier == null) {
                    context.visitAncestorElements((element) {
                      final widget = element.widget;
                      if (widget is InheritedNotifier<ValueNotifier<bool>>) {
                        scrollingNotifier = widget.notifier;
                        scrollingNotifier!.addListener(recordNotification);
                        return false;
                      }
                      return true;
                    });
                  }
                  return _NotifyScrollDuringLayout(
                    onLayout: () {
                      expect(
                        SchedulerBinding.instance.schedulerPhase,
                        SchedulerPhase.persistentCallbacks,
                      );
                      ScrollStartNotification(
                        metrics: FixedScrollMetrics(
                          minScrollExtent: 0,
                          maxScrollExtent: 100,
                          pixels: 110,
                          viewportDimension: 100,
                          axisDirection: AxisDirection.down,
                          devicePixelRatio: 1,
                        ),
                        context: context,
                      ).dispatch(context);
                      interactionStartedDuringLayout =
                          interaction.isInteracting;
                      notifiedDuringLayout = notificationPhases.isNotEmpty;
                    },
                    child: StatefulBuilder(
                      builder: (context, setState) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => clicks++),
                        child: Center(child: Text('clicks $clicks')),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(interactionStartedDuringLayout, isTrue);
      expect(notifiedDuringLayout, isFalse);
      expect(notificationPhases, [SchedulerPhase.postFrameCallbacks]);
      expect(observedScrolling, [false]);
      await tester.pump();
      expect(observedScrolling, [false, true]);
      await tester.tap(find.text('clicks 0'));
      await tester.pump();
      expect(find.text('clicks 1'), findsOneWidget);
      expect(clicks, 1);
      expect(tester.takeException(), isNull);
      scrollingNotifier!.removeListener(recordNotification);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'held drag keeps background work paused until scrolling ends',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollActivityGate(
            child: ListView.builder(
              controller: controller,
              itemExtent: 80,
              itemCount: 100,
              itemBuilder: (_, index) => Text('item $index'),
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      var commits = 0;
      interaction.scheduleCommit(key: 'held-drag', commit: () => commits++);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.position.isScrollingNotifier.value, isTrue);
      expect(interaction.isInteracting, isTrue);
      expect(commits, 0);
      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(commits, 0);
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(interaction.isInteracting, isFalse);
      expect(commits, 1);
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );

  for (final unmount in [false, true]) {
    testWidgets(
      'scroll protection releases on ${unmount ? 'unmount' : 'hide'}',
      (tester) async {
        const childKey = ValueKey('scroll-child');
        Widget shell({bool enabled = true}) => TickerMode(
          enabled: enabled,
          child: const ScrollActivityGate(child: SizedBox(key: childKey)),
        );
        await tester.pumpWidget(shell());
        void startScroll() => ScrollStartNotification(
          metrics: FixedScrollMetrics(
            minScrollExtent: 0,
            maxScrollExtent: 100,
            pixels: 0,
            viewportDimension: 100,
            axisDirection: AxisDirection.down,
            devicePixelRatio: 1,
          ),
          context: tester.element(find.byKey(childKey)),
        ).dispatch(tester.element(find.byKey(childKey)));

        startScroll();
        expect(interaction.isInteracting, isTrue);
        var commits = 0;
        interaction.scheduleCommit(
          key: 'scroll-result',
          commit: () => commits++,
        );
        await tester.pump();
        expect(commits, 0);
        final overlappingSource = Object();
        interaction.beginInteraction(overlappingSource);
        await tester.pumpWidget(
          unmount ? const SizedBox() : shell(enabled: false),
        );
        interaction.cancelInteraction(overlappingSource);
        expect(interaction.isInteracting, isFalse);
        await tester.pump();
        expect(commits, 1);

        if (!unmount) {
          startScroll();
          expect(interaction.isInteracting, isFalse);
          await tester.pumpWidget(shell());
          startScroll();
          expect(interaction.isInteracting, isTrue);
          await tester.pumpWidget(const SizedBox());
          expect(interaction.isInteracting, isFalse);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(commits, 1);
      },
    );
  }

  testWidgets(
    'scroll end releases UiInteractionCoordinator after a single idle delay without doubling',
    (tester) async {
      late BuildContext scope;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollActivityGate(
            child: Builder(
              builder: (context) {
                scope = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 1000,
        pixels: 0,
        viewportDimension: 200,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(metrics: metrics, context: scope).dispatch(scope);
      expect(interaction.isInteracting, isTrue);
      ScrollEndNotification(metrics: metrics, context: scope).dispatch(scope);
      await tester.pump(const Duration(milliseconds: 159));
      expect(interaction.isInteracting, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(interaction.isInteracting, isFalse);
    },
  );

  testWidgets(
    'scrollbar drag clears and suppresses fast scroll until drag ends',
    (tester) async {
      late BuildContext scope;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollActivityGate(
            child: Builder(
              builder: (context) {
                scope = context;
                return const SizedBox();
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
      void update(double pixels) => ScrollUpdateNotification(
        metrics: metrics(pixels),
        context: scope,
        scrollDelta: 1,
      ).dispatch(scope);

      // Start fast scrolling via normal fling updates.
      ScrollStartNotification(
        metrics: metrics(0),
        context: scope,
      ).dispatch(scope);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(50);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );

      // Grabbing the scrollbar immediately clears fast-scroll state, releases
      // coordinator deferral (for default deferVisualUpdates: false), and keeps
      // scrolling active across rapid thumb drags.
      ScrollbarDragNotification(isDragging: true).dispatch(scope);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isFalse,
      );
      expect(ScrollActivityGate.isScrollingWithoutDependencyOf(scope), isTrue);
      expect(interaction.isInteracting, isFalse);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(500);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isFalse,
      );
      expect(interaction.isInteracting, isFalse);

      // After releasing the scrollbar, normal fast updates detect fast scroll again.
      ScrollbarDragNotification(isDragging: false).dispatch(scope);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(500);
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 20));
      update(700);
      expect(
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(scope),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'scrollbar drag still defers coordinator updates when deferVisualUpdates is true',
    (tester) async {
      late BuildContext scope;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollActivityGate(
            deferVisualUpdates: true,
            child: Builder(
              builder: (context) {
                scope = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 1000,
        pixels: 0,
        viewportDimension: 200,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      );
      ScrollStartNotification(metrics: metrics, context: scope).dispatch(scope);
      ScrollbarDragNotification(isDragging: true).dispatch(scope);
      expect(interaction.isInteracting, isTrue);
      expect(interaction.isVisualUpdateDeferred, isTrue);
      ScrollEndNotification(metrics: metrics, context: scope).dispatch(scope);
      await tester.pump(const Duration(milliseconds: 160));
      expect(interaction.isInteracting, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _NotifyScrollDuringLayout extends SingleChildRenderObjectWidget {
  const _NotifyScrollDuringLayout({
    required this.onLayout,
    required super.child,
  });

  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNotifyScrollDuringLayout(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderNotifyScrollDuringLayout renderObject,
  ) {
    renderObject.onLayout = onLayout;
  }
}

class _RenderNotifyScrollDuringLayout extends RenderProxyBox {
  _RenderNotifyScrollDuringLayout(this.onLayout);

  VoidCallback onLayout;
  bool _notified = false;

  @override
  void performLayout() {
    super.performLayout();
    if (_notified) return;
    _notified = true;
    onLayout();
  }
}
