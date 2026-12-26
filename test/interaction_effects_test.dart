import 'dart:async';
import 'dart:math' as math;

import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/interaction_effects.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android interaction values retain the established touch behavior', () {
    final effects = AppInteractionEffects.forPlatform(TargetPlatform.android);
    expect(effects.animateDecorativeScale, isTrue);
    expect(effects.menuEnterDuration, const Duration(milliseconds: 200));
    expect(effects.menuExitDuration, const Duration(milliseconds: 200));
    expect(effects.overlayEnterDuration, const Duration(milliseconds: 260));
    expect(effects.overlayExitDuration, const Duration(milliseconds: 260));
    expect(effects.pagePushDuration, const Duration(milliseconds: 320));
    expect(effects.pagePopDuration, const Duration(milliseconds: 260));
    expect(effects.tabSwitchDuration, const Duration(milliseconds: 280));
    expect(
      effects.sessionDetailPushDuration,
      const Duration(milliseconds: 380),
    );
    expect(effects.sessionDetailPopDuration, const Duration(milliseconds: 320));
    expect(effects.menuBeginScale, 0.88);
    expect(effects.selectionMenuBeginScale, 0.92);
    expect(effects.iconPressScale(transport: false), 0.90);
    expect(effects.iconPressScale(transport: true), 0.92);
    expect(effects.textPressScale(scaleOnPress: true), 0.94);
    expect(effects.textPressScale(scaleOnPress: false), isNull);
    expect(effects.surfacePressScale, 0.98);
    expect(
      effects.buttonDuration(AppButtonFeedbackKind.icon, pressed: true),
      const Duration(milliseconds: 60),
    );
    expect(
      effects.buttonDuration(
        AppButtonFeedbackKind.icon,
        pressed: true,
        transport: true,
      ),
      const Duration(milliseconds: 70),
    );
    for (final kind in AppButtonFeedbackKind.values) {
      expect(
        effects.buttonDuration(kind, pressed: false),
        Duration(
          milliseconds: switch (kind) {
            AppButtonFeedbackKind.icon => 165,
            AppButtonFeedbackKind.text => 160,
            AppButtonFeedbackKind.surface => 180,
          },
        ),
      );
      if (kind != AppButtonFeedbackKind.icon) {
        expect(
          effects.buttonDuration(kind, pressed: true),
          Duration(
            milliseconds: kind == AppButtonFeedbackKind.surface ? 65 : 60,
          ),
        );
      }
    }
    for (final t in [0.0, 0.2, 0.5, 0.8, 1.0]) {
      expect(
        effects.overlayCurve.transform(t),
        const Cubic(0.18, 0.9, 0.25, 1).transform(t),
      );
      expect(
        effects.menuReverseCurve.transform(t),
        const Interval(0.20, 1, curve: Curves.easeInCubic).transform(t),
      );
      expect(
        effects.menuScaleCurve(pointerAnchored: false).transform(t),
        const Cubic(0.2, 0.92, 0.25, 1.032).transform(t),
      );
    }
  });

  test('Windows owns independent timing and fixed-size glyph effects', () {
    final android = AppInteractionEffects.forPlatform(TargetPlatform.android);
    final windows = AppInteractionEffects.forPlatform(TargetPlatform.windows);
    expect(windows, isNot(same(android)));
    expect(windows.animateDecorativeScale, isFalse);
    expect(windows.menuEnterDuration, const Duration(milliseconds: 140));
    expect(windows.menuExitDuration, const Duration(milliseconds: 100));
    expect(windows.overlayEnterDuration, const Duration(milliseconds: 150));
    expect(windows.overlayExitDuration, const Duration(milliseconds: 110));
    expect(windows.pagePushDuration, const Duration(milliseconds: 200));
    expect(windows.pagePopDuration, const Duration(milliseconds: 170));
    expect(windows.tabSwitchDuration, const Duration(milliseconds: 160));
    expect(windows.navigationExpandDuration, const Duration(milliseconds: 180));
    expect(
      windows.navigationCollapseDuration,
      const Duration(milliseconds: 160),
    );
    expect(windows.menuBeginScale, 1);
    expect(windows.selectionMenuBeginScale, 1);
    expect(windows.iconPressScale(transport: false), 1);
    expect(windows.iconPressScale(transport: true), 1);
    expect(windows.textPressScale(scaleOnPress: true), isNull);
    expect(windows.surfacePressScale, 1);
    for (final kind in AppButtonFeedbackKind.values) {
      expect(
        windows.buttonDuration(kind, pressed: true),
        const Duration(milliseconds: 70),
      );
      expect(
        windows.buttonDuration(kind, pressed: false),
        const Duration(milliseconds: 110),
      );
    }
    // Resolving and using desktop effects must not rewrite the touch profile.
    expect(
      AppInteractionEffects.forPlatform(TargetPlatform.android),
      same(android),
    );
    expect(android.menuEnterDuration, const Duration(milliseconds: 200));
    expect(android.iconPressScale(transport: false), 0.90);
    expect(android.animateDecorativeScale, isTrue);
  });

  testWidgets(
    'Android scale-fade defaults retain the original intermediate frames',
    (tester) async {
      const hostKey = ValueKey('default_panel_host');
      const childKey = ValueKey('default_panel_child');
      for (final progress in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            home: SizedBox(
              key: hostKey,
              child: Builder(
                builder: (context) => buildAppScaleFadeTransition(
                  context: context,
                  animation: AlwaysStoppedAnimation(progress),
                  child: const SizedBox(key: childKey, width: 180, height: 48),
                ),
              ),
            ),
          ),
        );
        final child = tester.renderObject<RenderBox>(find.byKey(childKey));
        final host = tester.renderObject<RenderBox>(find.byKey(hostKey));
        final curvedProgress = Curves.easeInOutCubic.transform(progress);
        expect(
          child.getTransformTo(host).entry(0, 0),
          closeTo(0.94 + 0.06 * curvedProgress, 0.0001),
        );
        expect(
          tester
              .widget<FadeTransition>(
                find.descendant(
                  of: find.byKey(hostKey),
                  matching: find.bySubtype<FadeTransition>(),
                ),
              )
              .opacity
              .value,
          curvedProgress,
        );
      }
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final brightness in Brightness.values) {
      for (final dpr in [1.0, 1.25, 1.5, 2.0]) {
        for (final size in [const Size(960, 600), const Size(1280, 800)]) {
          testWidgets('${platform.name} preserves its intermediate effects at '
              '${brightness.name}, DPR $dpr, $size', (tester) async {
            tester.view.devicePixelRatio = dpr;
            tester.view.physicalSize = size * dpr;
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(tester.view.resetPhysicalSize);
            final animation = AnimationController(
              vsync: tester,
              duration: const Duration(milliseconds: 260),
            );
            addTearDown(animation.dispose);
            final effects = AppInteractionEffects.forPlatform(platform);
            late StateSetter setPlaying;
            var playing = false;
            const hostKey = ValueKey('panel_host');
            const contentKey = ValueKey('panel_content');
            await tester.pumpWidget(
              MaterialApp(
                theme: ThemeData(platform: platform, brightness: brightness),
                home: Scaffold(
                  body: Column(
                    children: [
                      SizedBox(
                        key: hostKey,
                        width: 300,
                        height: 100,
                        child: Center(
                          child: Builder(
                            builder: (context) {
                              expect(
                                AppInteractionEffects.of(context),
                                same(effects),
                              );
                              return buildAppScaleFadeTransition(
                                context: context,
                                animation: animation,
                                beginScale: 0.88,
                                curve: effects.overlayCurve,
                                reverseCurve: effects.overlayReverseCurve,
                                child: const SizedBox(
                                  key: contentKey,
                                  width: 180,
                                  height: 48,
                                  child: Text('菜单 メニュー Menu'),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      StatefulBuilder(
                        builder: (context, setState) {
                          setPlaying = setState;
                          return AppPlaybackIconTransition(
                            child: Icon(
                              playing ? Icons.pause : Icons.play_arrow,
                              key: ValueKey(playing),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
            double panelScale() {
              final child = tester.renderObject<RenderBox>(
                find.byKey(contentKey),
              );
              final host = tester.renderObject<RenderBox>(find.byKey(hostKey));
              return child.getTransformTo(host).entry(0, 0);
            }

            final windows = platform == TargetPlatform.windows;
            expect(panelScale(), closeTo(windows ? 1 : 0.88, 0.0001));
            unawaited(animation.forward());
            setPlaying(() => playing = true);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 45));
            final transforms = tester.widgetList<Transform>(
              find.descendant(
                of: find.byType(AppPlaybackIconTransition),
                matching: find.byType(Transform),
              ),
            );
            if (windows) {
              expect(panelScale(), 1);
              expect(transforms, isEmpty);
            } else {
              expect(panelScale(), inExclusiveRange(0.88, 1));
              expect(
                transforms.where((t) => t.transform.entry(0, 1).abs() > 0.001),
                isNotEmpty,
              );
              final incoming = find.byKey(const ValueKey(true));
              final scale = tester
                  .widget<ScaleTransition>(
                    find
                        .ancestor(
                          of: incoming,
                          matching: find.byType(ScaleTransition),
                        )
                        .first,
                  )
                  .scale
                  .value;
              final iconProgress = 45 / kAppPlaybackIconDuration.inMilliseconds;
              expect(
                scale,
                closeTo(
                  0.68 + 0.32 * Curves.easeOutBack.transform(iconProgress),
                  0.0001,
                ),
              );
              final rotation = tester.widget<Transform>(
                find
                    .ancestor(of: incoming, matching: find.byType(Transform))
                    .first,
              );
              final angle =
                  -0.22 *
                  (1 - const Cubic(0.18, 0.9, 0.25, 1).transform(iconProgress));
              expect(
                rotation.transform.entry(1, 0),
                closeTo(math.sin(angle), 0.0001),
              );
            }
            await tester.pumpAndSettle();
            expect(panelScale(), 1);
            expect(find.byIcon(Icons.pause), findsOneWidget);
            expect(tester.takeException(), isNull);
          });
        }
      }
    }

    testWidgets('${platform.name} reduced motion renders immediately', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
              key: const ValueKey('reduced_motion_host'),
              builder: (context) => buildAppScaleFadeTransition(
                context: context,
                animation: const AlwaysStoppedAnimation(0),
                beginScale: 0.88,
                child: const AppPlaybackIconTransition(
                  child: Icon(Icons.pause),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.pause), findsOneWidget);
      for (final type in [ScaleTransition, AnimatedSwitcher, FadeTransition]) {
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('reduced_motion_host')),
            matching: find.byType(type),
          ),
          findsNothing,
        );
      }
      expect(tester.hasRunningAnimations, isFalse);
    });
  }
}
