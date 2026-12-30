import 'support/test_helpers.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show BackdropFilterLayer, OpacityLayer, RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/confirm_action_dialog.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';

Widget _feedbackApp({required Widget home, bool barGlassEnabled = false}) {
  return MaterialApp(
    theme: ThemeData.dark(useMaterial3: true).copyWith(
      extensions: [
        AppDesignTokens.dark.copyWith(barGlassEnabled: barGlassEnabled),
      ],
    ),
    home: home,
  );
}

Finder _feedbackFade() => find.ancestor(
  of: find
      .descendant(
        of: find.byType(AppFeedbackSurface),
        matching: find.byType(Row),
      )
      .first,
  matching: find.byType(FadeTransition),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final dpr in [1.0, 1.25, 1.5, 2.0]) {
      testWidgets(
        '${platform.name} feedback preserves its platform motion at $dpr DPI',
        (tester) async {
          setTestViewport(tester, const Size(1280, 800), dpr: dpr);
          late BuildContext feedbackContext;
          var actions = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    feedbackContext = context;
                    return const SizedBox();
                  },
                ),
              ),
            ),
          );
          showAppSnackBar(
            feedbackContext,
            '保存完了・保存成功',
            actionLabel: 'Done',
            onAction: () => actions++,
            duration: const Duration(minutes: 1),
          );
          await tester.pump();
          final surface = find.byType(AppFeedbackSurface);
          double scale() => tester
              .renderObject(surface)
              .getTransformTo(null)
              .entry(0, 0);
          final windows = platform == TargetPlatform.windows;
          final initialTop = tester.getTopLeft(surface).dy;
          expect(scale(), closeTo(windows ? 1 : 0.94, 0.00001));
          await tester.pump(const Duration(milliseconds: 50));
          if (windows) {
            expect(scale(), 1);
            expect(tester.getTopLeft(surface).dy, initialTop);
          } else {
            final progress = const Cubic(0.18, 0.9, 0.25, 1)
                .transform(50 / 280);
            expect(scale(), closeTo(0.94 + 0.06 * progress, 0.00001));
          }
          await tester.pump(const Duration(milliseconds: 110));
          final opacity = tester
              .widget<FadeTransition>(_feedbackFade().first)
              .opacity
              .value;
          expect(opacity, windows ? 1 : inExclusiveRange(0, 1));
          await tester.pumpAndSettle();
          expect(scale(), 1);
          await tester.tap(find.text('Done'));
          await tester.pump();
          expect(actions, 1);
          await tester.pump(const Duration(milliseconds: 121));
          await tester.pump();
          expect(surface, windows ? findsNothing : findsOneWidget);
          await tester.pumpAndSettle();
          expect(surface, findsNothing);
        },
      );
    }
  }

  for (final brightness in Brightness.values) {
    final glassOpacity = brightness == Brightness.dark
        ? AppGlassSurface.darkGlassOpacity
        : AppGlassSurface.lightGlassOpacity;
    testWidgets(
      'visible notification follows bar glass preference in $brightness',
      (tester) async {
        final enabled = ValueNotifier(false);
        addTearDown(enabled.dispose);
        final theme = ThemeData(brightness: brightness);
        late BuildContext feedbackContext;
        await tester.pumpWidget(
          ValueListenableBuilder<bool>(
            valueListenable: enabled,
            builder: (_, value, child) => MaterialApp(
              theme: theme.copyWith(
                extensions: [
                  (brightness == Brightness.dark
                          ? AppDesignTokens.dark
                          : AppDesignTokens.light)
                      .copyWith(barGlassEnabled: value),
                ],
              ),
              home: child,
            ),
            child: Scaffold(
              body: Builder(
                builder: (context) {
                  feedbackContext = context;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        showAppSnackBar(
          feedbackContext,
          'Saved',
          duration: const Duration(minutes: 1),
        );
        await tester.pumpAndSettle();
        final bounds = tester.getRect(find.byType(AppFeedbackSurface));
        for (final value in [false, true, false]) {
          enabled.value = value;
          await tester.pumpAndSettle();
          expect(find.text('Saved'), findsOneWidget);
          expect(tester.getRect(find.byType(AppFeedbackSurface)), bounds);
          expect(
            find.byType(BackdropFilter),
            value ? findsOneWidget : findsNothing,
          );
          final glass = find.byType(AppGlassSurface);
          expect(tester.widget<AppGlassSurface>(glass).enabled, value);
          final tint = tester.widget<ColoredBox>(
            find.descendant(of: glass, matching: find.byType(ColoredBox)).first,
          );
          expect(tint.color.a, closeTo(value ? glassOpacity : 1, .005));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
      variant: kBothPlatforms,
    );
  }
  testWidgets(
    'completion feedback defers catalog commits only during its fade',
    (tester) async {
      final interaction = UiInteractionCoordinator.instance;
      addTearDown(interaction.resetForTest);
      late BuildContext feedbackContext;
      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                feedbackContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      showAppSnackBar(feedbackContext, 'Refresh complete');
      await tester.pump();
      var commits = 0;
      interaction.scheduleCommit(
        key: 'refresh-result-test',
        structural: true,
        commit: () => commits++,
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(commits, 0);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump();
      expect(commits, 1);
      expect(find.text('Refresh complete'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(interaction.isInteracting, isFalse);
    },
  );

  test('continuous feedback deduplicates repeated values', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(() {
      AppInteractionFeedback.resetContinuous();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await AppInteractionFeedback.continuous(
      10,
      interval: const Duration(seconds: 1),
    );
    await AppInteractionFeedback.continuous(
      10,
      interval: const Duration(seconds: 1),
    );
    await AppInteractionFeedback.continuous(
      11,
      interval: const Duration(seconds: 1),
    );

    expect(calls, hasLength(1));
    expect(calls.single.method, 'HapticFeedback.vibrate');
  });

  test('reset allows continuous feedback to start a new interaction', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(() {
      AppInteractionFeedback.resetContinuous();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await AppInteractionFeedback.continuous(10);
    AppInteractionFeedback.resetContinuous();
    await AppInteractionFeedback.continuous(10);

    expect(calls, hasLength(2));
  });

  test('trigger maps semantic levels and respects disabled flag and Windows', () async {
    final calls = <MethodCall>[];
    final previousHaptics = AppInteractionFeedback.hapticFeedbackEnabled;
    AppInteractionFeedback.hapticFeedbackEnabled = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(() {
      AppInteractionFeedback.hapticFeedbackEnabled = previousHaptics;
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await AppInteractionFeedback.trigger(AppInteractionFeedbackType.tap);
    await AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    await AppInteractionFeedback.trigger(
      AppInteractionFeedbackType.confirmation,
    );
    await AppInteractionFeedback.trigger(AppInteractionFeedbackType.destructive);

    expect(
      calls.map((c) => (c.method, c.arguments)),
      [
        ('HapticFeedback.vibrate', 'HapticFeedbackType.lightImpact'),
        ('HapticFeedback.vibrate', 'HapticFeedbackType.selectionClick'),
        ('HapticFeedback.vibrate', 'HapticFeedbackType.mediumImpact'),
        ('HapticFeedback.vibrate', 'HapticFeedbackType.heavyImpact'),
      ],
    );

    calls.clear();
    AppInteractionFeedback.hapticFeedbackEnabled = false;
    await AppInteractionFeedback.trigger(AppInteractionFeedbackType.confirmation);
    expect(calls, isEmpty);

    AppInteractionFeedback.hapticFeedbackEnabled = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await AppInteractionFeedback.trigger(AppInteractionFeedbackType.confirmation);
    expect(calls, isEmpty);
  });

  testWidgets(
    'snackbar triggers haptics only for warnings and non-undo errors',
    (tester) async {
      final calls = <MethodCall>[];
      final previousHaptics = AppInteractionFeedback.hapticFeedbackEnabled;
      AppInteractionFeedback.hapticFeedbackEnabled = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            calls.add(call);
            return null;
          });
      addTearDown(() {
        AppInteractionFeedback.hapticFeedbackEnabled = previousHaptics;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      late BuildContext feedbackContext;
      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                feedbackContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      calls.clear();
      showAppSnackBar(feedbackContext, 'Info');
      showAppSnackBar(
        feedbackContext,
        'Success',
        tone: AppFeedbackTone.success,
      );
      showAppSnackBar(
        feedbackContext,
        'Removed',
        tone: AppFeedbackTone.destructive,
        isUndoAction: true,
        actionLabel: 'Undo',
        onAction: () {},
      );
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'HapticFeedback.vibrate'),
        isEmpty,
      );

      showAppSnackBar(
        feedbackContext,
        'Warning',
        tone: AppFeedbackTone.warning,
      );
      showAppSnackBar(
        feedbackContext,
        'Failed',
        tone: AppFeedbackTone.destructive,
      );
      await tester.pump();
      expect(
        calls.where((c) => c.method == 'HapticFeedback.vibrate'),
        hasLength(2),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: kAndroidPlatform,
  );

  testWidgets('top feedback action invokes callback and dismisses surface', (
    tester,
  ) async {
    var actionCount = 0;

    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showAppSnackBar(
                  context,
                  'Check the folder and retry.',
                  tone: AppFeedbackTone.destructive,
                  title: 'Import failed',
                  actionLabel: 'Retry',
                  onAction: () => actionCount++,
                  duration: const Duration(seconds: 10),
                );
              },
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pump();

    expect(find.text('Import failed'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(actionCount, 1);
    expect(find.text('Import failed'), findsOneWidget);
    final fade = tester.widget<FadeTransition>(_feedbackFade());
    await tester.pump(const Duration(milliseconds: 150));
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    await tester.tap(find.text('Retry'), warnIfMissed: false);
    expect(actionCount, 1);
    await tester.pump(const Duration(milliseconds: 150));
    expect(fade.opacity.value, closeTo(0, 0.001));
    await tester.pumpAndSettle();
    expect(find.text('Import failed'), findsNothing);
  });

  testWidgets('undoable removal updates in place and resets its window', (
    tester,
  ) async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    final committed = <String>[];

    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                const SizedBox(height: 140),
                TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    context,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('test', 'one'),
                      commit: () => committed.add('one'),
                      undo: () {},
                    ),
                    message: 'Removed one',
                    batchMessage: (count) => 'Removed $count',
                    undoLabel: 'Undo',
                    failureMessage: 'Failed',
                  ),
                  child: const Text('Remove one'),
                ),
                TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    context,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('test', 'two'),
                      commit: () => committed.add('two'),
                      undo: () {},
                    ),
                    message: 'Removed two',
                    batchMessage: (count) => 'Removed $count',
                    undoLabel: 'Undo',
                    failureMessage: 'Failed',
                  ),
                  child: const Text('Remove two'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Remove one'));
    await tester.pump();
    expect(find.text('Undo (5s)'), findsOneWidget);
    expect(find.text('Removed one'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    final fade = _feedbackFade();
    final firstFadeAnimation = tester.widget<FadeTransition>(fade).opacity;
    await tester.tap(find.text('Remove two'));
    await tester.pump();
    expect(
      identical(
        tester.widget<FadeTransition>(fade).opacity,
        firstFadeAnimation,
      ),
      isTrue,
    );
    expect(find.text('Undo (5s)'), findsOneWidget);
    expect(find.text('Removed 2'), findsOneWidget);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(committed, isEmpty);
    for (var i = 0; i < 35; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(committed, <String>['one', 'two']);
  });

  testWidgets('replacement across overlays ends only the old action contract', (
    tester,
  ) async {
    late BuildContext rootContext;
    late BuildContext scopedContext;
    final overlayKey = GlobalKey<OverlayState>();
    final dismissals = <String>[];
    var oldActions = 0;
    var newActions = 0;
    await tester.pumpWidget(
      _feedbackApp(
        home: Builder(
          builder: (context) {
            rootContext = context;
            return MobileOverlayInset(
              bottomInset: 0,
              menuOverlayKey: overlayKey,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Builder(
                    builder: (context) {
                      scopedContext = context;
                      return const SizedBox();
                    },
                  ),
                  Overlay(key: overlayKey),
                ],
              ),
            );
          },
        ),
      ),
    );
    showAppSnackBar(
      rootContext,
      'Old feedback',
      actionLabel: 'Old action',
      onAction: () => oldActions++,
      onDismissed: (reason) => dismissals.add('old:$reason'),
    );
    await tester.pumpAndSettle();
    showAppSnackBar(
      scopedContext,
      'New feedback',
      actionLabel: 'New action',
      onAction: () => newActions++,
      onDismissed: (reason) => dismissals.add('new:$reason'),
    );
    expect(dismissals, ['old:${AppFeedbackDismissReason.replaced}']);
    await tester.pump();
    expect(find.text('Old feedback'), findsOneWidget);
    expect(find.text('New feedback'), findsOneWidget);
    // A queued old callback is also rejected before the next painted frame.
    tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Old action'))
        .onPressed!();
    expect(oldActions, 0);
    await tester.pumpAndSettle();
    expect(find.text('Old feedback'), findsNothing);
    expect(dismissals, ['old:${AppFeedbackDismissReason.replaced}']);
    await tester.tap(find.text('New action'));
    expect(newActions, 1);
    expect(dismissals, [
      'old:${AppFeedbackDismissReason.replaced}',
      'new:${AppFeedbackDismissReason.action}',
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(AppFeedbackSurface), findsNothing);
  });

  testWidgets(
    'timeout keeps its deadline and then fades noninteractive pixels',
    (tester) async {
      final semantics = tester.ensureSemantics();
      late BuildContext feedbackContext;
      final dismissals = <AppFeedbackDismissReason>[];
      var actions = 0;
      await tester.pumpWidget(
        _feedbackApp(
          home: Builder(
            builder: (context) {
              feedbackContext = context;
              return const Scaffold();
            },
          ),
        ),
      );
      showAppSnackBar(
        feedbackContext,
        'Expiring notice',
        duration: const Duration(seconds: 1),
        actionLabel: 'Deadline action',
        onAction: () => actions++,
        onDismissed: dismissals.add,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final fade = tester.widget<FadeTransition>(_feedbackFade());
      await tester.pump(const Duration(milliseconds: 699));
      expect(fade.opacity.value, 1);
      expect(dismissals, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(dismissals, [AppFeedbackDismissReason.timeout]);
      expect(find.text('Expiring notice'), findsOneWidget);
      expect(find.semantics.byLabel('Deadline action'), findsNothing);
      await tester.pump(const Duration(milliseconds: 150));
      expect(fade.opacity.value, inExclusiveRange(0, 1));
      await tester.tap(find.text('Deadline action'), warnIfMissed: false);
      expect(actions, 0);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.text('Expiring notice'), findsNothing);
      expect(dismissals, [AppFeedbackDismissReason.timeout]);
      semantics.dispose();
    },
  );

  testWidgets(
    'feedback expires at its deadline without waiting for fade frames',
    (tester) async {
      late BuildContext feedbackContext;
      final dismissals = <AppFeedbackDismissReason>[];
      await tester.pumpWidget(
        _feedbackApp(
          home: Builder(
            builder: (context) {
              feedbackContext = context;
              return const Scaffold();
            },
          ),
        ),
      );
      showAppSnackBar(
        feedbackContext,
        'One second notice',
        duration: const Duration(seconds: 1),
        onDismissed: dismissals.add,
      );
      await tester.pump();
      // No intermediate animation frames are delivered before the deadline.
      await tester.pump(const Duration(seconds: 1));
      expect(dismissals, [AppFeedbackDismissReason.timeout]);
      expect(find.text('One second notice'), findsNothing);
    },
  );

  testWidgets(
    'reduced motion dismisses feedback without retaining fade pixels',
    (tester) async {
      late BuildContext feedbackContext;
      var actions = 0;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Builder(
            builder: (context) {
              feedbackContext = context;
              return const Scaffold();
            },
          ),
        ),
      );
      showAppSnackBar(
        feedbackContext,
        'Notice',
        actionLabel: 'Dismiss notice',
        onAction: () => actions++,
      );
      await tester.pump();
      expect(_feedbackFade(), findsNothing);
      await tester.tap(find.text('Dismiss notice'));
      await tester.pump();
      expect(actions, 1);
      expect(find.byType(AppFeedbackSurface), findsNothing);
    },
  );

  testWidgets('feedback height follows the title capsule and wrapped text', (
    tester,
  ) async {
    late BuildContext feedbackContext;
    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              feedbackContext = context;
              return const Align(
                alignment: Alignment.topCenter,
                child: HeaderTopCapsule(title: 'Title'),
              );
            },
          ),
        ),
      ),
    );

    final capsuleHeight = tester.getSize(find.byType(HeaderTopCapsule)).height;
    final feedback = find.byType(AppFeedbackSurface);
    double? settledTop;
    Future<double> show(
      String message, {
      String? title,
      bool undo = false,
    }) async {
      showAppSnackBar(
        feedbackContext,
        message,
        title: title,
        isUndoAction: undo,
        actionLabel: undo ? 'Undo' : null,
        onAction: undo ? () {} : null,
      );
      if (settledTop != null) {
        await tester.pump();
        expect(tester.getTopLeft(feedback).dy, settledTop);
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.getTopLeft(feedback).dy, settledTop);
      }
      await tester.pumpAndSettle();
      settledTop ??= tester.getTopLeft(feedback).dy;
      expect(tester.getTopLeft(feedback).dy, settledTop);
      return tester.getSize(feedback).height;
    }

    expect(await show('One line'), capsuleHeight);
    expect(
      await show('Removed', undo: true),
      AppControlMetrics.compactButtonHeight + AppSpacing.xxs * 2,
    );
    final twoLines = await show('First line\nSecond line');
    expect(twoLines, greaterThan(capsuleHeight));
    expect(
      await show('First line\nSecond line', title: 'Title'),
      greaterThan(twoLines),
    );
    expect(await show('One line'), capsuleHeight);
  });

  testWidgets(
    'undo gives text feedback and restores pending removals',
    (tester) async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      var commits = 0;
      var undos = 0;
      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUndoableRemovalFeedback(
                  context,
                  service: service,
                  action: UndoableRemovalAction(
                    key: const UndoableRemovalKey('test', 'one'),
                    commit: () => commits++,
                    undo: () => undos++,
                  ),
                  message: 'Removed',
                  batchMessage: (count) => 'Removed $count',
                  undoLabel: 'Undo',
                  failureMessage: 'Failed',
                ),
                child: const Text('Remove'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final undo = find.text('Undo (5s)');
      final button = find.ancestor(of: undo, matching: find.byType(TextButton));
      final buttonRect = tester.getRect(button);
      final surfaceRect = tester.getRect(find.byType(AppFeedbackSurface));
      expect(surfaceRect.right - buttonRect.right, closeTo(AppSpacing.xxs, 0.01));
      expect(buttonRect.top - surfaceRect.top, closeTo(AppSpacing.xxs, 0.01));
      expect(surfaceRect.bottom - buttonRect.bottom, closeTo(AppSpacing.xxs, 0.01));
      final restingRect = tester.getRect(undo);
      Color? undoColor() =>
          tester.renderObject<RenderParagraph>(undo).text.style?.color;
      final restingColor = undoColor();
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      final pointer = await tester.createGesture(
        kind: isWindows ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      if (isWindows) {
        await pointer.addPointer(
          location: tester.getCenter(find.text('Removed')),
        );
        await pointer.moveTo(restingRect.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        expect(tester.getRect(undo), restingRect);
        expect(tester.getRect(button), buttonRect);
        expect(undoColor(), isNot(restingColor));
      }

      await pointer.down(restingRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(button), buttonRect);
      expect(tester.getRect(undo), restingRect);
      expect(undoColor(), isNot(restingColor));
      expect(undos, 0);
      await pointer.up();
      if (isWindows) await pointer.removePointer();
      await tester.pump();

      expect(undos, 1);
      expect(commits, 0);
      expect(service.state.hiddenKeys, isEmpty);
    },
    variant: kBothPlatforms,
  );

  testWidgets('swiping undoable feedback commits the pending removal', (
    tester,
  ) async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    var commits = 0;
    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showUndoableRemovalFeedback(
                context,
                service: service,
                action: UndoableRemovalAction(
                  key: const UndoableRemovalKey('test', 'swipe'),
                  commit: () => commits++,
                  undo: () {},
                ),
                message: 'Removed',
                batchMessage: (count) => 'Removed $count',
                undoLabel: 'Undo',
                failureMessage: 'Failed',
              ),
              child: const Text('Remove'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Remove'));
    await tester.pump();
    await tester.drag(find.byType(Dismissible), const Offset(-500, 0));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(commits, 1);
    expect(service.state.hasPending, isFalse);
  });

  testWidgets('ordinary feedback queues behind active undoable removal', (
    tester,
  ) async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    var commits = 0;
    var undos = 0;
    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                const SizedBox(height: 140),
                TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    context,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('test', 'replace'),
                      commit: () => commits++,
                      undo: () => undos++,
                    ),
                    message: 'Removed',
                    batchMessage: (count) => 'Removed $count',
                    undoLabel: 'Undo',
                    failureMessage: 'Failed',
                  ),
                  child: const Text('Remove'),
                ),
                TextButton(
                  onPressed: () => showAppSnackBar(context, 'Ordinary'),
                  child: const Text('Replace'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    // Routine toast must NOT evict or prematurely commit the undo banner.
    expect(commits, 0);
    expect(find.text('Removed'), findsOneWidget);
    expect(find.text('Ordinary'), findsNothing);

    // Clicking Undo restores the item, then shows the queued routine toast.
    await tester.tap(find.textContaining('Undo'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(undos, 1);
    expect(commits, 0);
    expect(find.text('Ordinary'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'undoable commit error still displays via root overlay after page pops',
    (tester) async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: [AppDesignTokens.dark.copyWith(barGlassEnabled: false)],
          ),
          home: const Scaffold(body: Text('Home')),
        ),
      );
      unawaited(
        navigatorKey.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (pageContext) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    pageContext,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('popped', 'item'),
                      commit: () => throw StateError('disk error'),
                      undo: () {},
                    ),
                    message: 'Deleted item',
                    batchMessage: (c) => 'Deleted $c',
                    undoLabel: 'Undo',
                    failureMessage: 'Delete failed',
                  ),
                  child: const Text('Delete'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      // Pop the originating page before the 5s undo window expires.
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);

      await tester.pump(kUndoableRemovalFeedbackDuration);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.textContaining('Delete failed'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('top feedback can be dismissed by swiping horizontally', (
    tester,
  ) async {
    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showAppSnackBar(
                  context,
                  'Saved successfully.',
                  tone: AppFeedbackTone.success,
                  duration: const Duration(seconds: 10),
                );
              },
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pump();

    final dismissible = find.byType(Dismissible);
    expect(dismissible, findsOneWidget);
    expect(
      tester.widget<Dismissible>(dismissible).direction,
      DismissDirection.horizontal,
    );

    await tester.drag(dismissible, const Offset(-500, 0));
    await tester.pumpAndSettle();

    expect(find.text('Saved successfully.'), findsNothing);

    await tester.tap(find.text('Show'));
    await tester.pump();
    await tester.drag(dismissible, const Offset(500, 0));
    await tester.pumpAndSettle();

    expect(find.text('Saved successfully.'), findsNothing);
  });

  testWidgets(
    'top feedback clips one glass surface and keeps icon on the left',
    (tester) async {
      Widget buildSurface() {
        return _feedbackApp(
          barGlassEnabled: true,
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: AppFeedbackSurface(
                  tone: AppFeedbackTone.info,
                  icon: Icons.info_outline_rounded,
                  title: 'Notice',
                  message: 'Operation is still running.',
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildSurface());
      await tester.pumpAndSettle();

      final surface = find.byType(AppFeedbackSurface);
      final clip = tester.widget<ClipRRect>(
        find.descendant(of: surface, matching: find.byType(ClipRRect)),
      );
      expect(
        clip.borderRadius,
        BorderRadius.circular(AppDesignTokens.dark.radiusCapsule),
      );
      expect(
        find.descendant(of: surface, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      expect(
        tester.getCenter(find.byIcon(Icons.info_outline_rounded)).dx,
        lessThan(tester.getCenter(find.text('Operation is still running.')).dx),
      );
      final glass = find.descendant(
        of: surface,
        matching: find.byType(AppGlassSurface),
      );
      expect(glass, findsOneWidget);
      expect(tester.getRect(glass), tester.getRect(surface));
      final tint = tester.widget<ColoredBox>(
        find.descendant(of: glass, matching: find.byType(ColoredBox)).first,
      );
      expect(tint.color.a, closeTo(AppGlassSurface.darkGlassOpacity, 0.001));
    },
  );

  testWidgets(
    'top feedback follows platform motion while its glass fades in',
    (tester) async {
      await tester.pumpWidget(
        _feedbackApp(
          barGlassEnabled: true,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppSnackBar(
                  context,
                  'Added to playlist',
                  tone: AppFeedbackTone.success,
                  duration: const Duration(seconds: 10),
                ),
                child: const Text('Add'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add'));
      await tester.pump();

      final surface = find.byType(AppFeedbackSurface);
      expect(_feedbackFade(), findsOneWidget);
      expect(
        find.ancestor(of: surface, matching: find.byType(SlideTransition)),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.descendant(of: surface, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );

      final entranceTopLeft = tester.getTopLeft(surface);
      final entranceCenter = tester.getCenter(surface);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      await tester.pump(const Duration(milliseconds: 60));
      double blurProgress() => tester
          .widget<AppGlassSurface>(find.byType(AppGlassSurface))
          .blurProgress;
      final earlyBlur = blurProgress();
      expect(earlyBlur, inExclusiveRange(0, 1));
      final backdrop = tester.layers.whereType<BackdropFilterLayer>().single;
      for (var layer = backdrop.parent; layer != null; layer = layer.parent) {
        expect(
          layer is OpacityLayer && layer.alpha != 255,
          isFalse,
          reason: 'The entering blur needs to sample the page directly.',
        );
      }
      await tester.pump(const Duration(milliseconds: 80));
      expect(blurProgress(), inExclusiveRange(earlyBlur, 1));
      await tester.pumpAndSettle();
      expect(blurProgress(), 1);
      final settledTopLeft = tester.getTopLeft(surface);
      final settledCenter = tester.getCenter(surface);
      final windows = Theme.of(tester.element(surface)).platform ==
          TargetPlatform.windows;
      expect(
        entranceTopLeft.dy,
        windows ? settledTopLeft.dy : lessThan(settledTopLeft.dy),
      );
      expect(settledCenter.dx, closeTo(entranceCenter.dx, 1.0));
    },
    variant: kBothPlatforms,
  );

  for (final (size, navigationWidth) in [
    (const Size(1280, 800), 260.0),
    (const Size(390, 820), 0.0),
  ]) {
    testWidgets('top feedback aligns with the header second row at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.only(left: navigationWidth, top: 8),
              child: Stack(
                key: const ValueKey<String>('main_page_canvas'),
                fit: StackFit.expand,
                children: [
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: TopPageHeader(
                      topCapsuleTitle: 'Library',
                      title: 'Actions',
                    ),
                  ),
                  Center(
                    child: Builder(
                      builder: (context) => TextButton(
                        onPressed: () => showAppSnackBar(context, 'Feedback'),
                        child: const Text('Trigger'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();

      final secondRow = find.ancestor(
        of: find.text('Actions'),
        matching: find.byType(HeaderFloatingSurface),
      );
      final feedbackRect = tester.getRect(find.byType(AppFeedbackSurface));
      final secondRowRect = tester.getRect(secondRow);
      expect(feedbackRect.top, secondRowRect.top);
      expect(feedbackRect.bottom, secondRowRect.bottom);
      expect(feedbackRect.center.dx, closeTo(secondRowRect.center.dx, 0.5));
      expect(
        feedbackRect.width,
        closeTo(secondRowRect.width.clamp(0.0, 500.0), 0.5),
      );
    });
  }

  for (final size in [const Size(1280, 800), const Size(580, 320)]) {
    testWidgets('feedback from menu stays inside content at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 180,
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showAppSnackBar(
                        context,
                        'A long feedback message that must wrap within the content area. ' *
                            4,
                      ),
                      child: const Text('Menu trigger'),
                    ),
                  ),
                ),
                const Expanded(
                  child: ColoredBox(
                    key: ValueKey<String>('main_page_canvas'),
                    color: Colors.black,
                    child: SizedBox.expand(),
                  ),
                ),
                const SizedBox(width: 40),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Menu trigger'));
      await tester.pumpAndSettle();
      final surface = find.byType(AppFeedbackSurface);
      final surfaceRect = tester.getRect(surface);
      final canvas = tester.getRect(
        find.byKey(const ValueKey<String>('main_page_canvas')),
      );
      final availableWidth = canvas.width - AppPageHeaderMetrics.padding.horizontal;
      expect(
        surfaceRect.left,
        greaterThanOrEqualTo(canvas.left + AppPageHeaderMetrics.padding.left),
      );
      expect(
        surfaceRect.right,
        lessThanOrEqualTo(canvas.right - AppPageHeaderMetrics.padding.right),
      );
      expect(surfaceRect.width, closeTo(availableWidth.clamp(0.0, 500.0), 0.5));
      expect(surfaceRect.center.dx, closeTo(canvas.center.dx, 0.5));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });
  }

  for (final scopedOverlay in [false, true]) {
    testWidgets(
      'feedback follows split pages and resizing with scoped overlay $scopedOverlay',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final service = UndoableRemovalService();
        addTearDown(service.dispose);
        var commits = 0;
        Widget trigger(String label) {
          final button = Center(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUndoableRemovalFeedback(
                  context,
                  service: service,
                  action: UndoableRemovalAction(
                    key: UndoableRemovalKey('split', label),
                    commit: () => commits++,
                    undo: () {},
                  ),
                  message: '$label feedback',
                  batchMessage: (count) => '$label feedback $count',
                  undoLabel: 'Undo',
                  failureMessage: 'Failed',
                ),
                child: Text(label),
              ),
            ),
          );
          if (!scopedOverlay) return button;
          final overlayKey = GlobalKey<OverlayState>();
          return MobileOverlayInset(
            bottomInset: 0,
            menuOverlayKey: overlayKey,
            child: Stack(
              fit: StackFit.expand,
              children: [
                button,
                Overlay(key: overlayKey),
              ],
            ),
          );
        }

        await tester.pumpWidget(
          _feedbackApp(
            home: Scaffold(
              body: Row(
                children: [
                  const SizedBox(width: 260),
                  Expanded(
                    child: ColoredBox(
                      key: const ValueKey('main_page_canvas'),
                      color: Colors.black,
                      child: trigger('Main'),
                    ),
                  ),
                  const SizedBox(width: 1),
                  Expanded(
                    child: Navigator(
                      key: const ValueKey('detail_navigator'),
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => Scaffold(body: trigger('Detail')),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final surface = find.byType(AppFeedbackSurface);
        void expectPageBounds(String key) {
          final page = tester.getRect(find.byKey(ValueKey(key)));
          final rect = tester.getRect(surface);
          final availableWidth =
              page.width - AppPageHeaderMetrics.padding.horizontal;
          expect(
            rect.left,
            greaterThanOrEqualTo(page.left + AppPageHeaderMetrics.padding.left),
          );
          expect(
            rect.right,
            lessThanOrEqualTo(page.right - AppPageHeaderMetrics.padding.right),
          );
          expect(rect.width, closeTo(availableWidth.clamp(0.0, 500.0), 0.5));
          expect(rect.center.dx, closeTo(page.center.dx, 0.5));
        }

        await tester.tap(find.text('Main'));
        await tester.pumpAndSettle();
        expectPageBounds('main_page_canvas');
        if (scopedOverlay) {
          tester.view.physicalSize = const Size(1380, 800);
          await tester.pumpAndSettle();
          expectPageBounds('main_page_canvas');
        }
        await tester.tap(find.text('Detail'));
        await tester.pumpAndSettle();
        expectPageBounds('detail_navigator');
        tester.view.physicalSize = const Size(1480, 800);
        await tester.pumpAndSettle();
        expectPageBounds('detail_navigator');
        expect(tester.takeException(), isNull);
        expect(service.state.pendingCount, 2);
        await tester.tap(find.textContaining('Undo'));
        await tester.pump();
        expect(service.state.pendingCount, 0);
        expect(commits, 0);
        await tester.pumpAndSettle();
      },
      variant: kBothPlatforms,
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final size in [
      const Size(1280, 800),
      const Size(800, 400),
      const Size(400, 800),
    ]) {
      testWidgets('top feedback stays bounded and centered on $platform at $size', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _feedbackApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 120,
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () =>
                          showAppSnackBar(context, 'Page feedback'),
                      child: const Text('Trigger'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Trigger'));
        await tester.pumpAndSettle();

        final surface = find.byType(AppFeedbackSurface);
        final rect = tester.getRect(surface);
        expect(
          rect.width,
          closeTo(
            (size.width - AppPageHeaderMetrics.padding.horizontal).clamp(
              0.0,
              500.0,
            ),
            0.5,
          ),
        );
        expect(rect.center.dx, closeTo(size.width / 2, 0.5));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  testWidgets('disposing a page overlay commits its pending removal', (
    tester,
  ) async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    var commits = 0;
    final overlayKey = GlobalKey<OverlayState>();
    await tester.pumpWidget(
      _feedbackApp(
        home: MobileOverlayInset(
          bottomInset: 0,
          menuOverlayKey: overlayKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showUndoableRemovalFeedback(
                      context,
                      service: service,
                      action: UndoableRemovalAction(
                        key: const UndoableRemovalKey('page', 'track'),
                        commit: () => commits++,
                        undo: () {},
                      ),
                      message: 'Removed',
                      batchMessage: (count) => 'Removed $count',
                      undoLabel: 'Undo',
                      failureMessage: 'Failed',
                    ),
                    child: const Text('Remove'),
                  ),
                ),
              ),
              Overlay(key: overlayKey),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(service.state.pendingCount, 1);
    await tester.pumpWidget(_feedbackApp(home: const Scaffold()));
    await tester.pumpAndSettle();
    expect(service.state.pendingCount, 0);
    expect(commits, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-destructive confirmation uses the requested action', (
    tester,
  ) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showConfirmActionDialog(
                  context: context,
                  title: 'Open settings',
                  message: 'Change this permission in system settings.',
                  cancelLabel: 'Cancel',
                  confirmLabel: 'Open settings',
                  confirmIcon: Icons.settings_rounded,
                  isDestructive: false,
                );
              },
              child: const Text('Show settings prompt'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show settings prompt'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.settings_rounded), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Open settings'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('destructive removal prompt displays and updates countdown', (
    tester,
  ) async {
    await tester.pumpWidget(
      _feedbackApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showAppSnackBar(
                  context,
                  'Item deleted',
                  tone: AppFeedbackTone.destructive,
                );
              },
              child: const Text('Delete'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Delete'));
    await tester.pump();

    expect(find.text('Item deleted (5s)'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1050));
    expect(find.text('Item deleted (4s)'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('Item deleted (3s)'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('Item deleted (2s)'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('Item deleted (1s)'), findsOneWidget);
  });

  testWidgets(
    'new feedback updates in place on existing surface without fade in/out flashing',
    (tester) async {
      await tester.pumpWidget(
        _feedbackApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  const SizedBox(height: 140),
                  TextButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      'First message',
                      duration: const Duration(seconds: 5),
                    ),
                    child: const Text('First'),
                  ),
                  TextButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      'Second message',
                      tone: AppFeedbackTone.success,
                      title: 'Updated title',
                      duration: const Duration(seconds: 5),
                    ),
                    child: const Text('Second'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Trigger first message
      await tester.tap(find.text('First'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 300),
      ); // Finish initial fade-in

      expect(find.text('First message'), findsOneWidget);
      final fade = _feedbackFade();
      final firstFadeAnimation = tester.widget<FadeTransition>(fade).opacity;
      expect(firstFadeAnimation.value, 1.0);

      // Trigger second message while first is showing
      await tester.tap(find.text('Second'));
      await tester.pump();

      // Verify it updated in place without restarting fade animation
      expect(find.text('Second message'), findsOneWidget);
      expect(find.text('Updated title'), findsOneWidget);
      expect(find.text('First message'), findsOneWidget);
      final updatedFade = _feedbackFade();
      final updatedFadeAnimation = tester
          .widget<FadeTransition>(updatedFade)
          .opacity;
      expect(identical(updatedFadeAnimation, firstFadeAnimation), isTrue);
      expect(
        updatedFadeAnimation.value,
        1.0,
      ); // Kept fully opaque without flashing
      await tester.pump(const Duration(milliseconds: 150));
      final textFade = find
          .ancestor(
            of: find.text('Second message'),
            matching: find.byType(FadeTransition),
          )
          .first;
      expect(
        tester.widget<FadeTransition>(textFade).opacity.value,
        inExclusiveRange(0, 1),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        tester.widget<FadeTransition>(textFade).opacity.value,
        closeTo(1, 0.001),
      );
      await tester.pumpAndSettle();
      expect(find.text('First message'), findsNothing);
      expect(find.text('Second message'), findsOneWidget);
    },
  );

  testWidgets(
    'both undo paths expire at five seconds with accessible navigation',
    (tester) async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      var commits = 0;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
            child: child!,
          ),
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: [AppDesignTokens.dark.copyWith(barGlassEnabled: false)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUndoableRemovalFeedback(
                  context,
                  service: service,
                  action: UndoableRemovalAction(
                    key: const UndoableRemovalKey('a11y', 'item'),
                    commit: () => commits++,
                    undo: () {},
                  ),
                  message: 'Removed',
                  batchMessage: (c) => 'Removed $c',
                  undoLabel: 'Undo',
                  failureMessage: 'Failed',
                ),
                child: const Text('Remove'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Remove'));
      await tester.pump();
      final undoTextElement = tester.element(find.text('Undo (5s)'));
      Focus.of(undoTextElement).requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 4999));
      expect(find.text('Undo (1s)'), findsOneWidget);
      expect(commits, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(commits, 1);
      await tester.pumpAndSettle();
      expect(find.byType(AppFeedbackSurface), findsNothing);

      AppFeedbackDismissReason? reason;
      showAppSnackBar(
        tester.element(find.text('Remove')),
        'Removed',
        isUndoAction: true,
        actionLabel: 'Undo',
        onAction: () {},
        onDismissed: (value) => reason = value,
      );
      await tester.pump();
      expect(find.text('Undo (5s)'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(reason, isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(reason, AppFeedbackDismissReason.timeout);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'focused undo toast unfocuses on outside tap or Escape and commits',
    (tester) async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      var commits = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            platform: TargetPlatform.windows,
            extensions: [AppDesignTokens.dark.copyWith(barGlassEnabled: false)],
          ),
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    context,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('focus-unstick', 'item'),
                      commit: () => commits++,
                      undo: () {},
                    ),
                    message: 'Removed',
                    batchMessage: (c) => 'Removed $c',
                    undoLabel: 'Undo',
                    failureMessage: 'Failed',
                  ),
                  child: const Text('Remove'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final undoText = find.textContaining('Undo (');
      Focus.of(tester.element(undoText)).requestFocus();
      await tester.pump();
      expect(Focus.of(tester.element(undoText)).hasFocus, isTrue);

      // Clicking empty space outside the toast releases focus so timer resumes.
      await tester.tapAt(const Offset(10, 500));
      await tester.pump();
      expect(Focus.of(tester.element(undoText)).hasFocus, isFalse);

      await tester.pump(kUndoableRemovalFeedbackDuration);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(commits, 1);
      expect(find.byType(AppFeedbackSurface), findsNothing);

      // Trigger again and verify Escape also releases focus pause.
      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      Focus.of(tester.element(undoText)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(Focus.of(tester.element(undoText)).hasFocus, isFalse);

      await tester.pump(kUndoableRemovalFeedbackDuration);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(commits, 2);
      expect(find.byType(AppFeedbackSurface), findsNothing);
    },
  );

  testWidgets(
    'Windows hover cannot block undo expiry or queued feedback',
    (tester) async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      var commits = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            platform: TargetPlatform.windows,
            extensions: [AppDesignTokens.dark.copyWith(barGlassEnabled: false)],
          ),
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showUndoableRemovalFeedback(
                    context,
                    service: service,
                    action: UndoableRemovalAction(
                      key: const UndoableRemovalKey('hover-unstick', 'item'),
                      commit: () => commits++,
                      undo: () {},
                    ),
                    message: 'Removed',
                    batchMessage: (c) => 'Removed $c',
                    undoLabel: 'Undo',
                    failureMessage: 'Failed',
                  ),
                  child: const Text('Remove'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final center = tester.getCenter(find.byType(AppFeedbackSurface));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: center);
      showAppSnackBar(tester.element(find.text('Remove')), 'Saved');
      await tester.pump(const Duration(seconds: 2));
      expect(commits, 0);
      expect(find.text('Undo (3s)'), findsOneWidget);
      expect(find.text('Saved'), findsNothing);

      final undoFocus = Focus.of(tester.element(find.text('Undo (3s)')));
      undoFocus.requestFocus();
      await tester.pump();
      expect(undoFocus.hasFocus, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(commits, 1);
      expect(find.text('Saved'), findsOneWidget);
      await mouse.moveTo(tester.getCenter(find.byType(AppFeedbackSurface)));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(commits, 1);
      expect(find.byType(AppFeedbackSurface), findsNothing);
    },
  );
}
