import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/widgets/app_fixed_extent_wheel.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_speed_controls.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_subtitle_panel.dart';
import 'package:doujin_audio/features/player/presentation/timer_tab.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/runtime_test_models.dart';

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  group('Windows mouse wheel single-line scrolling', () {
    testWidgets(
      'TimerTab duration picker scrolls exactly 1 unit per wheel event on Windows',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final fixture = AppRuntimeWidgetTestFixture();
          addTearDown(fixture.dispose);

          await tester.pumpWidget(
            fixture.build(
              const TimerTab(
                showHeader: false,
                useSafeArea: false,
                compactOnly: true,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Find the 3 wheel pickers: hours, minutes, seconds
          final wheels = find.byType(ListWheelScrollView);
          expect(wheels, findsNWidgets(3));
          final minutesWheel = wheels.at(1);
          final controller = tester.widget<ListWheelScrollView>(minutesWheel).controller! as FixedExtentScrollController;
          final initialItem = controller.selectedItem;

          final wheelLocation = tester.getCenter(minutesWheel);
          final pointer = TestPointer(1, PointerDeviceKind.mouse);
          pointer.hover(wheelLocation);

          // A typical Windows mouse wheel notch has dy = 100
          // On Windows, it must only scroll exactly +1 item
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(controller.selectedItem, initialItem + 1);

          // Scroll again
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(controller.selectedItem, initialItem + 2);

          // Reverse wheel
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, -100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(controller.selectedItem, initialItem + 1);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'SpeedWheelPage scrolls exactly 1 speed step per wheel event on Windows',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final speedCalls = <double>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == 'setSpeed') {
                speedCalls.add(
                  ((call.arguments as Map)['speed'] as num).toDouble(),
                );
              }
              return <String, Object?>{'ok': true, 'value': null};
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              notificationsChannel,
              (_) async => <String, Object?>{'ok': true, 'value': null},
            );
        try {
          final fixture = AppRuntimeWidgetTestFixture(
            providedNativePlaybackRepository: NativePlaybackRepository(
              bridge: NativePlaybackBridge.instance,
            ),
          );
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(nativePlaybackChannel, null);
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(notificationsChannel, null);
            fixture.dispose();
          });

          final session = PlaybackSession(
            id: 'test-session',
            currentTrackPath: '/track.mp3',
            loopMode: SessionLoopMode.single,
            nonSingleLoopMode: SessionLoopMode.single,
            volume: 1,
            createdAt: DateTime(2026),
            state: const PlayerState(false, ProcessingState.ready),
          )
            ..loadedPath = '/track.mp3'
            ..speed = 1.0;

          session.loadedPath = session.currentTrackPath;
          fixture.playbackService.registerSession(session);
          fixture.playbackService.syncSlice(
            activeSessions: [session],
            playingSessionCount: 0,
            focusedSessionId: session.id,
            coverGeneration: 1,
            isInitialized: true,
          );

          final snapshot = fixture.runtimeGraph.playback.sessionSnapshotById(session.id)!;

          await tester.pumpWidget(
            fixture.build(
              SizedBox(
                width: 300,
                height: 400,
                child: SpeedWheelPage(
                  session: snapshot,
                  playback: fixture.runtimeGraph.playback,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final wheelFinder = find.descendant(
            of: find.byKey(const ValueKey('playback_speed_wheel')),
            matching: find.byType(ListWheelScrollView),
          );
          expect(wheelFinder, findsOneWidget);
          final fadeMask = find.ancestor(
            of: wheelFinder,
            matching: find.byType(AppWheelEdgeFadeMask),
          );
          expect(fadeMask, findsOneWidget);
          expect(
            tester
                .widget<ShaderMask>(
                  find.descendant(
                    of: fadeMask,
                    matching: find.byType(ShaderMask),
                  ),
                )
                .blendMode,
            BlendMode.dstIn,
          );

          FixedExtentScrollController currentController() =>
              tester.widget<ListWheelScrollView>(wheelFinder).controller! as FixedExtentScrollController;

          // 1.0x is at index 6 in [0.25, 0.5, 0.75, 0.85, 0.9, 0.95, 1.0, 1.05, 1.1, ...]
          expect(currentController().selectedItem, 6);

          final wheelLocation = tester.getCenter(wheelFinder);
          final pointer = TestPointer(1, PointerDeviceKind.mouse);
          pointer.hover(wheelLocation);

          // 1 wheel notch down (dy = 100) advances by exactly 1 step to index 7 (1.05x)
          final wheelBeforeScroll = tester.widget<ListWheelScrollView>(
            wheelFinder,
          );
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          expect(
            tester.widget<ListWheelScrollView>(wheelFinder),
            same(wheelBeforeScroll),
          );
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pumpAndSettle();

          expect(currentController().selectedItem, 7); // 1.05x
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const ValueKey('restore_playback_speed')),
                )
                .onPressed,
            isNotNull,
          );
          expect(speedCalls, <double>[1.05]);
          expect(session.speed, 1.05);

          // Scroll again -> index 8 (1.1x)
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pumpAndSettle();

          expect(currentController().selectedItem, 8); // 1.1x
          expect(session.speed, 1.1);

          // Reverse wheel -> index 7 (1.05x)
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, -100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(currentController().selectedItem, 7); // 1.05x

          await tester.pumpAndSettle();
          expect(session.speed, 1.05);

          await tester.tap(find.byKey(const ValueKey('restore_playback_speed')));
          await tester.pumpAndSettle();
          expect(currentController().selectedItem, 6);
          expect(session.speed, 1.0);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'SessionSubtitlePanel timeline scrolls exactly 1 cue line per wheel event on Windows',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final fixture = AppRuntimeWidgetTestFixture();
          addTearDown(fixture.dispose);

          final cues = List.generate(
            10,
            (i) => SubtitleCue(
              start: Duration(seconds: i * 10),
              end: Duration(seconds: i * 10 + 5),
              text: 'Subtitle cue line $i',
            ),
          );

          final track = MusicTrack(
            path: '/library/track.mp3',
            displayName: 'Test track',
            groupKey: '/library',
            groupTitle: 'Album',
            groupSubtitle: '/library',
            isSingle: true,
          );
          final subtitleTrack = SubtitleTrack(
            sourcePath: '/library/track.srt',
            cues: cues,
          );
          final subtitleService = PlaybackSubtitleService(
            trackResolver: (_) => track,
            subtitleLoader: (_, _) async => subtitleTrack,
          );
          await subtitleService.load(track.path);

          final session = PlaybackSession(
            id: 'test-session',
            currentTrackPath: track.path,
            loopMode: SessionLoopMode.single,
            nonSingleLoopMode: SessionLoopMode.single,
            volume: 1,
            createdAt: DateTime(2026),
            state: const PlayerState(false, ProcessingState.ready),
          );
          session.loadedPath = session.currentTrackPath;
          fixture.playbackService.registerSession(session);
          fixture.playbackService.syncSlice(
            activeSessions: [session],
            playingSessionCount: 0,
            focusedSessionId: session.id,
            coverGeneration: 1,
            isInitialized: true,
          );
          final snapshot = fixture.runtimeGraph.playback.sessionSnapshotById(session.id)!;

          await tester.pumpWidget(
            fixture.build(
              SizedBox(
                width: 400,
                height: 300,
                child: SessionSubtitlePanel(
                  session: snapshot,
                ),
              ),
              subtitleService: subtitleService,
            ),
          );
          await tester.pumpAndSettle();

          final listFinder = find.byKey(const ValueKey('subtitle_timeline_list'));
          expect(listFinder, findsOneWidget);

          final timelineView = find.byType(TimelineSubtitleView);
          final dynamic state = tester.state(timelineView);
          expect(state.debugFocusedIndex, 0);

          final scrollLocation = tester.getCenter(listFinder);
          final pointer = TestPointer(1, PointerDeviceKind.mouse);
          pointer.hover(scrollLocation);

          // A single wheel notch down (dy = 100) on Windows should advance exactly 1 line
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));

          expect(state.debugFocusedIndex, 1);

          // Another wheel notch down -> cue 2
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));

          expect(state.debugFocusedIndex, 2);

          // Wheel notch up -> cue 1
          tester.binding.handlePointerEvent(
            pointer.scroll(const Offset(0, -100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));

          expect(state.debugFocusedIndex, 1);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  testWidgets(
    'SpeedWheelPage touch selection survives a stale parent snapshot',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final speedCalls = <double>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == 'setSpeed') {
              speedCalls.add(
                ((call.arguments as Map)['speed'] as num).toDouble(),
              );
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      try {
        final fixture = AppRuntimeWidgetTestFixture(
          providedNativePlaybackRepository: NativePlaybackRepository(
            bridge: NativePlaybackBridge.instance,
          ),
        );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(nativePlaybackChannel, null);
          fixture.dispose();
        });
        final session = PlaybackSession(
          id: 'touch-speed',
          currentTrackPath: '/track.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.ready),
        )
            ..loadedPath = '/track.mp3'
            ..speed = 1.0;
        session.loadedPath = session.currentTrackPath;
          fixture.playbackService.registerSession(session);
        fixture.playbackService.syncSlice(
          activeSessions: [session],
          playingSessionCount: 0,
          focusedSessionId: session.id,
          coverGeneration: 1,
          isInitialized: true,
        );
        final staleSnapshot = fixture.runtimeGraph.playback.sessionSnapshotById(
          session.id,
        )!;
        Widget page() => fixture.build(
          SizedBox(
            width: 300,
            height: 400,
            child: SpeedWheelPage(
              session: staleSnapshot,
              playback: fixture.runtimeGraph.playback,
            ),
          ),
        );

        await tester.pumpWidget(page());
        await tester.pumpAndSettle();
        final wheel = find.descendant(
          of: find.byKey(const ValueKey('playback_speed_wheel')),
          matching: find.byType(ListWheelScrollView),
        );
        await tester.drag(wheel, const Offset(0, -52));
        await tester.pumpAndSettle();

        expect(session.speed, 1.05);
        expect(speedCalls, <double>[1.05]);
        await tester.pumpWidget(page());
        await tester.pumpAndSettle();
        final controller =
            tester.widget<ListWheelScrollView>(wheel).controller!
                as FixedExtentScrollController;
        expect(controller.selectedItem, 7);
        expect(session.speed, 1.05);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
