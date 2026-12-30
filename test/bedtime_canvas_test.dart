import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/media/time_text_formatters.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';
import 'package:doujin_audio/core/platform/video_display_platform_gateway.dart';
import 'package:doujin_audio/core/widgets/target_countdown_builder.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/bedtime_canvas_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:doujin_audio/features/settings/application/settings_state.dart';

import 'support/app_runtime_test_fixture.dart';

final class _RecordingBedtimePowerPlatformService extends PowerPlatformService {
  _RecordingBedtimePowerPlatformService() : super(isAndroidOverride: false);

  final List<bool> keepScreenOnCalls = <bool>[];

  @override
  Future<bool> setKeepScreenOn(bool enabled) async {
    keepScreenOnCalls.add(enabled);
    return true;
  }
}

final class _RecordingBedtimeVideoDisplayGateway
    implements VideoDisplayPlatformGateway {
  int beginCalls = 0;
  final List<double> brightnessValues = <double>[];
  final List<String> endTokens = <String>[];

  @override
  Future<NativeResult<PlatformBrightnessLease>> beginBrightnessControl() async {
    beginCalls++;
    return const NativeSuccess<PlatformBrightnessLease>(
      PlatformBrightnessLease(
        token: 'bedtime-brightness-token',
        brightness: 0.5,
      ),
    );
  }

  @override
  Future<NativeResult<void>> setBrightness(
    String token,
    double brightness,
  ) async {
    brightnessValues.add(brightness);
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> endBrightnessControl(String token) async {
    endTokens.add(token);
    return const NativeSuccess<void>();
  }
}

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  group('BedtimeCanvasPage', () {
    late _RecordingBedtimePowerPlatformService powerService;
    late AppRuntimeWidgetTestFixture fixture;

    setUp(() {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      BedtimeCanvasPage.idleDimDelay = const Duration(seconds: 15);
      powerService = _RecordingBedtimePowerPlatformService();
      fixture = AppRuntimeWidgetTestFixture(powerPlatformService: powerService);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            nativePlaybackChannel,
            (_) async => <String, Object?>{'ok': true, 'value': null},
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      BedtimeCanvasPage.idleDimDelay = const Duration(seconds: 15);
      fixture.dispose();
    });

    Future<void> performDoubleTap(WidgetTester tester, Finder finder) async {
      final center = tester.getCenter(finder);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump();
    }

    testWidgets(
      'ten countdown ticks rebuild only status and preserve language and cancel updates',
      (tester) async {
        fixture.timerService
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 1)
          ..timerActive = true
          ..timerRemaining = const Duration(minutes: 1);
        fixture.timer.syncPresentationState();
        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();
        await tester.pump();
        var canvasBuilds = 0;
        var statusBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          if (element.widget is BedtimeCanvasPage) canvasBuilds++;
          if (element.widget.runtimeType.toString() == '_BedtimeTimerStatus') {
            statusBuilds++;
          }
          previous?.call(element, builtOnce);
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        // Publish ten authoritative one-second snapshots without advancing the
        // independent minute clock or breathing animation in this scope test.
        for (var second = 1; second <= 10; second++) {
          final remaining = Duration(seconds: 60 - second);
          fixture.timerService.timerRemaining = remaining;
          fixture.timer.syncPresentationState();
          await tester.pump();
          await tester.pump();
          expect(
            find.text(
              '${fixture.languageProvider.tr('sleep_countdown')}  '
              '${formatDurationCompact(remaining)}',
            ),
            findsOneWidget,
          );
        }
        expect(canvasBuilds, 0);
        expect(statusBuilds, 10);
        await fixture.languageProvider.setLanguage(AppLanguage.en);
        await tester.pump();
        await tester.pump();
        expect(
          find.text(
            '${fixture.languageProvider.tr('sleep_countdown')}  '
            '${formatDurationCompact(const Duration(seconds: 50))}',
          ),
          findsOneWidget,
        );
        fixture.timer.cancelTimer();
        await tester.pump();
        await tester.pump();
        expect(
          find.text(fixture.languageProvider.tr('no_timer_set')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'idle countdown ticks leave the status static until touch',
      (tester) async {
        fixture.timerService
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 2)
          ..timerActive = true
          ..timerRemaining = const Duration(minutes: 2);
        fixture.timer.syncPresentationState();
        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump(const Duration(seconds: 15));
        await tester.pumpAndSettle();

        final label = fixture.languageProvider.tr('sleep_countdown');
        final idleStatus = find.text(label);
        final idleText = tester.widget<Text>(idleStatus);
        for (var seconds = 104; seconds > 94; seconds--) {
          fixture.timerService.timerRemaining = Duration(seconds: seconds);
          fixture.timer.syncPresentationState();
          await tester.pump();
          await tester.pump();
          expect(tester.widget<Text>(idleStatus), same(idleText));
        }

        await tester.tap(find.byType(BedtimeCanvasPage));
        await tester.pump();
        expect(find.text('$label  01:35'), findsOneWidget);
        await tester.pump(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        expect(idleStatus, findsOneWidget);

        fixture.timer.cancelTimer();
        await tester.pump();
        await tester.pump();
        expect(
          find.text(fixture.languageProvider.tr('no_timer_set')),
          findsOneWidget,
        );
      },
    );

    testWidgets('refreshes the clock on resume after a hidden interval', (
      tester,
    ) async {
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();

      final clock = find.textContaining(RegExp(r'^\d{2}:\d{2}$'));
      final visibleClock = tester.widget<Text>(clock);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(minutes: 2));
      expect(tester.widget<Text>(clock), same(visibleClock));

      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      final resumedClock = tester.widget<Text>(clock);
      expect(resumedClock, isNot(same(visibleClock)));
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      expect(tester.widget<Text>(clock), isNot(same(resumedClock)));
    });

    testWidgets('keyboard and accessibility exits require confirmation', (
      tester,
    ) async {
      final i18n = fixture.languageProvider;
      await tester.pumpWidget(
        fixture.build(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => BedtimeCanvasPage.open(context),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byType(BedtimeCanvasPage), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text(i18n.tr('bedtime_exit_confirm')), findsOneWidget);
      await tester.tap(find.text(i18n.tr('cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(BedtimeCanvasPage), findsOneWidget);
      final exit = tester.getSemantics(
        find.bySemanticsLabel(RegExp(RegExp.escape(i18n.tr('bedtime_exit')))),
      );
      exit.owner!.performAction(
        exit.id,
        SemanticsAction.tap,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text(i18n.tr('bedtime_exit')));
      await tester.pumpAndSettle();
      expect(find.byType(BedtimeCanvasPage), findsNothing);
      expect(powerService.keepScreenOnCalls, [true, false]);
    });

    testWidgets('large countdown and back hints fit short screens', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 240);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      await fixture.languageProvider.setLanguage(AppLanguage.en);
      fixture.timerService
        ..timerActive = true
        ..timerRemaining = const Duration(hours: 10);
      fixture.timer.syncPresentationState();
      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.binding.handlePopRoute();
      await tester.pump();
      final timer = find.textContaining(
        fixture.languageProvider.tr('sleep_countdown'),
      );
      final hint = find.byKey(const ValueKey('bedtime_back_blocked_hint'));
      expect(
        tester.getBottomLeft(timer).dy,
        lessThan(tester.getTopLeft(hint).dy),
      );
      expect(
        tester
            .getBottomLeft(
              find.text(fixture.languageProvider.tr('bedtime_controls_hint')),
            )
            .dy,
        lessThanOrEqualTo(240),
      );
      expect(tester.takeException(), isNull);
    });

    for (final highContrast in [false, true]) {
      testWidgets(
        'bottom hint stays readable with high contrast $highContrast',
        (tester) async {
          await tester.pumpWidget(
            fixture.build(
              Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    highContrast: highContrast,
                    disableAnimations: true,
                  ),
                  child: const BedtimeCanvasPage(),
                ),
              ),
            ),
          );
          final hintText = find.text(
            fixture.languageProvider.tr('bedtime_controls_hint'),
          );
          final hintFade = find.byKey(
            const ValueKey<String>('bedtime_bottom_hint_fade'),
          );
          double effectiveOpacity() =>
              tester.widget<Text>(hintText).style!.color!.a *
              tester.widget<AnimatedOpacity>(hintFade).opacity;

          expect(
            effectiveOpacity(),
            closeTo(highContrast ? 0.72 : 0.36, 0.001),
          );
          await tester.pump(BedtimeCanvasPage.idleDimDelay);
          expect(
            effectiveOpacity(),
            closeTo(highContrast ? 0.48 : 0.18, 0.001),
          );
        },
      );
    }

    testWidgets('opens above a nested navigator and manages keepScreenOn', (
      tester,
    ) async {
      await tester.pumpWidget(
        fixture.build(
          Center(
            child: SizedBox(
              width: 320,
              height: 240,
              child: Navigator(
                onGenerateRoute: (settings) => MaterialPageRoute(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        onPressed: () {
                          unawaited(BedtimeCanvasPage.open(context));
                        },
                        child: const Text('Open Bedtime Canvas'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(powerService.keepScreenOnCalls, isEmpty);

      // Open BedtimeCanvasPage.
      await tester.tap(find.text('Open Bedtime Canvas'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(powerService.keepScreenOnCalls, equals([true]));
      final canvas = find.byType(BedtimeCanvasPage);
      expect(
        tester.getRect(canvas),
        Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio),
      );

      // Long press for 2 seconds to exit
      final center = tester.getCenter(canvas);
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // Still on page at 1 second
      expect(find.byType(BedtimeCanvasPage), findsOneWidget);

      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // System cleanup belongs to disposal, after the final exit frame paints.
      await tester.pumpAndSettle();

      // BedtimeCanvasPage should be popped, and keepScreenOn(false) called
      expect(find.byType(BedtimeCanvasPage), findsNothing);
      expect(powerService.keepScreenOnCalls, equals([true, false]));
    });

    testWidgets('shows the active countdown with track-end pause enabled', (
      tester,
    ) async {
      final i18n = fixture.languageProvider;
      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.pump();
      expect(find.text(i18n.tr('no_timer_set')), findsOneWidget);

      fixture.timer.configureTimer(
        TimerMode.manual,
        const Duration(minutes: 30),
      );
      fixture.timer.startCountdown();
      fixture.timer.setStopAfterCurrentTrack(true);
      await tester.pump();

      expect(find.textContaining(i18n.tr('sleep_countdown')), findsOneWidget);
      expect(find.text(i18n.tr('waiting_for_track_end')), findsNothing);

      fixture.timer.cancelTimer();
      await tester.pump();
    });

    testWidgets(
      'expired trigger timer does not display waiting_to_start_countdown',
      (tester) async {
        final i18n = fixture.languageProvider;
        fixture.timerService
          ..timerMode = TimerMode.trigger
          ..timerDuration = const Duration(minutes: 15)
          ..timerActive = false
          ..timerRemaining = const Duration(minutes: 15);
        fixture.timer.syncPresentationState();

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();
        expect(
          find.text(i18n.tr('waiting_to_start_countdown')),
          findsOneWidget,
        );

        fixture.timerService
          ..timerActive = false
          ..timerRemaining = Duration.zero;
        fixture.timer.syncPresentationState();
        await tester.pump();
        await tester.pump();

        expect(
          find.text(i18n.tr('waiting_to_start_countdown')),
          findsNothing,
        );
        expect(find.text(i18n.tr('no_timer_set')), findsOneWidget);
      },
    );

    testWidgets(
      'double tap pauses and resumes multiple selected/playing sessions (not first in playlist)',
      (tester) async {
        // Session 1: first in playlist, paused
        final session1 = PlaybackSession(
          id: 'test-session-1',
          currentTrackPath: '/music/track1.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.ready),
        );
        // Session 2: playing
        final session2 = PlaybackSession(
          id: 'test-session-2',
          currentTrackPath: '/music/track2.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.6,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        // Session 3: playing
        final session3 = PlaybackSession(
          id: 'test-session-3',
          currentTrackPath: '/music/track3.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.7,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );

        fixture.playbackService.registerSession(session1);
        fixture.playbackService.registerSession(session2);
        fixture.playbackService.registerSession(session3);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session1, session2, session3],
          playingSessionCount: 2,
          focusedSessionId: session2.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();

        // 1. Double tap while sessions 2 & 3 are playing -> should pause them
        await performDoubleTap(tester, find.byType(BedtimeCanvasPage));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

        // Update sessions to paused state
        session2.state = const PlayerState(false, ProcessingState.ready);
        session3.state = const PlayerState(false, ProcessingState.ready);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session1, session2, session3],
          playingSessionCount: 0,
          focusedSessionId: session2.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        await tester.pump(const Duration(seconds: 1)); // drain feedback

        // 2. Double tap while paused -> should resume sessions 2 & 3, NOT session 1!
        await performDoubleTap(tester, find.byType(BedtimeCanvasPage));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        // Session 1 remains not playing
        expect(session1.effectivePlaying, isFalse);

        // Drain feedback timer before test end
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('late pause completion does not update a closed canvas', (
      tester,
    ) async {
      final session = PlaybackSession(
        id: 'late-pause-session',
        currentTrackPath: '/music/track.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.8,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(session);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 1,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      final pauseResult = Completer<Map<String, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == 'pauseAll') return pauseResult.future;
            return <String, Object?>{'ok': true, 'value': null};
          });

      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await performDoubleTap(tester, find.byType(BedtimeCanvasPage));
      await tester.pumpWidget(const SizedBox.shrink());
      pauseResult.complete(<String, Object?>{'ok': true, 'value': null});
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(tester.takeException(), isNull);
    });

    testWidgets('vertical drag does not adjust volume', (tester) async {
      final sessionA = PlaybackSession(
        id: 'test-session-a',
        currentTrackPath: '/music/a.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.5,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      final sessionB = PlaybackSession(
        id: 'test-session-b',
        currentTrackPath: '/music/b.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.6,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(sessionA);
      fixture.playbackService.registerSession(sessionB);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[sessionA, sessionB],
        playingSessionCount: 2,
        focusedSessionId: sessionA.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.pump();

      final initialVolumeA = sessionA.volume;
      final initialVolumeB = sessionB.volume;

      await tester.drag(find.byType(BedtimeCanvasPage), const Offset(0, -100));
      await tester.pump();

      expect(sessionA.volume, initialVolumeA);
      expect(sessionB.volume, initialVolumeB);

      // Drain the double-tap recognizer timer before test teardown.
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('horizontal swipe does not perform track skipping', (
      tester,
    ) async {
      final session = PlaybackSession(
        id: 'test-session-no-swipe',
        currentTrackPath: '/music/test.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.5,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(session);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 1,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.pump();

      // Swipe left (negative X) -> should not skip track
      await tester.fling(
        find.byType(BedtimeCanvasPage),
        const Offset(-400, 0),
        1000,
      );
      await tester.pump();

      expect(find.byIcon(Icons.skip_next_rounded), findsNothing);
      expect(find.byIcon(Icons.skip_previous_rounded), findsNothing);

      // Bottom hint mentions both double-tap play/pause and hold-to-exit.
      final i18n = fixture.languageProvider;
      expect(find.text(i18n.tr('bedtime_controls_hint')), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('isCanvasActive flag reflects page active lifecycle', (
      tester,
    ) async {
      expect(BedtimeCanvasPage.isCanvasActive, isFalse);

      await tester.pumpWidget(
        fixture.build(
          Navigator(
            onGenerateRoute: (settings) => MaterialPageRoute(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    unawaited(BedtimeCanvasPage.open(context));
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(BedtimeCanvasPage.isCanvasActive, isFalse);

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(BedtimeCanvasPage.isCanvasActive, isTrue);

      Navigator.of(tester.element(find.byType(BedtimeCanvasPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(BedtimeCanvasPage.isCanvasActive, isFalse);
    });

    testWidgets(
      'acquires brightness lease at 0.01 and restores it on dispose',
      (tester) async {
        final display = _RecordingBedtimeVideoDisplayGateway();
        await tester.pumpWidget(
          fixture.build(
            Navigator(
              onGenerateRoute: (settings) => MaterialPageRoute(
                builder: (context) => const BedtimeCanvasPage(),
              ),
            ),
            overrides: [
              videoDisplayPlatformGatewayProvider.overrideWithValue(display),
            ],
          ),
        );
        await tester.pump();

        expect(display.beginCalls, equals(1));
        expect(display.brightnessValues, equals([0.01]));
        expect(display.endTokens, isEmpty);

        Navigator.of(tester.element(find.byType(BedtimeCanvasPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(display.endTokens, equals(['bedtime-brightness-token']));
      },
    );

    testWidgets(
      'reduced motion stops breathing and preserves idle and touch lifecycle',
      (tester) async {
        final reduced = ValueNotifier<bool>(true);
        addTearDown(reduced.dispose);
        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<bool>(
              valueListenable: reduced,
              child: const BedtimeCanvasPage(),
              builder: (context, disabled, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: disabled),
                child: child!,
              ),
            ),
          ),
        );
        final fade = find
            .ancestor(
              of: find.textContaining(':'),
              matching: find.byType(FadeTransition),
            )
            .first;
        double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
        await tester.pump(const Duration(seconds: 2));
        expect(opacity(), 0.36);
        await tester.tap(find.byType(BedtimeCanvasPage));
        await tester.pump(const Duration(seconds: 2));
        expect(opacity(), 0.36);
        reduced.value = false;
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(opacity(), greaterThan(0.18));
        reduced.value = true;
        await tester.pump();
        expect(opacity(), 0.36);
        await tester.pump(const Duration(seconds: 16));
        expect(opacity(), 0.22);
        reduced.value = false;
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(opacity(), 0.22);
        await tester.tap(find.byType(BedtimeCanvasPage));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(opacity(), greaterThan(0.24));
        reduced.value = true;
        await tester.pump();
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final hold = await tester.startGesture(
          tester.getCenter(find.byType(BedtimeCanvasPage)),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(BedtimeCanvasPage), findsOneWidget);
        await hold.up();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 16));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'stops breathing animation after idleDimDelay and wakes upon touch',
      (tester) async {
        BedtimeCanvasPage.idleDimDelay = const Duration(seconds: 15);

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();

        // Initially breathing animation is active
        // Fast forward 15 seconds: idle timeout triggers animateTo(0.0)
        await tester.pump(const Duration(seconds: 15));
        // Wait for animateTo(0.0) duration (1200ms) to complete
        await tester.pump(const Duration(milliseconds: 1300));

        // After stopping at 0.0, the opacity should be at baseline 0.22
        final textFinder = find.textContaining(':');
        expect(textFinder, findsOneWidget);
        final breathingFade = find.ancestor(
          of: textFinder,
          matching: find.byType(FadeTransition),
        );
        expect(breathingFade, findsOneWidget);
        expect(
          tester.widget<FadeTransition>(breathingFade).opacity.value,
          closeTo(0.22, 0.01),
        );

        // Touch the screen (PointerDown) to wake breathing animation
        final center = tester.getCenter(find.byType(BedtimeCanvasPage));
        final gesture = await tester.startGesture(center);
        await tester.pump();
        await gesture.up();
        await tester.pump();

        // Advance 2 seconds into breathing animation (tween between 0.22 and 0.44)
        await tester.pump(const Duration(seconds: 2));
        expect(
          tester.widget<FadeTransition>(breathingFade).opacity.value,
          greaterThan(0.24),
        );
        final breathingContent = tester.widget<FadeTransition>(breathingFade);
        await tester.pump(const Duration(milliseconds: 100));
        // The clock owns its minute tick, independent of the breathing frames.
        expect(
          tester.widget<FadeTransition>(breathingFade).child,
          same(breathingContent.child),
        );
      },
    );

    testWidgets('keeps screen on without audio or timer until the page exits', (
      tester,
    ) async {
      await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
      await tester.pump();

      expect(powerService.keepScreenOnCalls, equals([true]));

      await tester.pump(const Duration(hours: 8));
      expect(powerService.keepScreenOnCalls, equals([true]));
      await tester.tap(find.byType(BedtimeCanvasPage));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(powerService.keepScreenOnCalls, equals([true]));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(powerService.keepScreenOnCalls, equals([true, false]));
    });

    testWidgets(
      'audio playback keeps screen on and prevents inactivity timeout',
      (tester) async {
        final session = PlaybackSession(
          id: 'test-session-power',
          currentTrackPath: '/music/test.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        fixture.playbackService.registerSession(session);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session],
          playingSessionCount: 1,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();

        expect(powerService.keepScreenOnCalls, equals([true]));

        await tester.pump(const Duration(minutes: 5));
        expect(powerService.keepScreenOnCalls, equals([true]));

        // A pause, buffering gap, or completed timer must not turn the display off.
        session.state = const PlayerState(false, ProcessingState.ready);
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        await tester.pump(const Duration(minutes: 5));
        expect(powerService.keepScreenOnCalls, equals([true]));
      },
    );

    testWidgets(
      'unattended sleep mode never sends a playback pause or stop command',
      (tester) async {
        final session = PlaybackSession(
          id: 'unattended',
          currentTrackPath: '/music/unattended.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        fixture.playback.registerSession(session);
        final commands = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              commands.add(call.method);
              return <String, Object?>{'ok': true, 'value': null};
            });

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();
        commands.clear();
        for (final duration in [
          const Duration(seconds: 16),
          const Duration(minutes: 3),
          const Duration(hours: 8),
        ]) {
          await tester.pump(duration);
          expect(commands, isEmpty);
          expect(session.effectivePlaying, isTrue);
          expect(powerService.keepScreenOnCalls, [true]);
        }

        await tester.pumpWidget(const SizedBox.shrink());
        expect(commands, isEmpty);
        expect(powerService.keepScreenOnCalls, [true, false]);
      },
    );

    testWidgets(
      'idle auto-resume retains its status without a UI countdown ticker',
      (tester) async {
        fixture.timerService
          ..autoResumeAt = DateTime.now().add(const Duration(hours: 1))
          ..pausedByTimerSessionIds.add('paused-by-timer');
        fixture.timer.syncPresentationState();

        await tester.pumpWidget(fixture.build(const BedtimeCanvasPage()));
        await tester.pump();
        final countdown = find.byType(TargetCountdownBuilder);
        expect(countdown, findsOneWidget);

        await tester.pump(const Duration(minutes: 2, seconds: 5));
        expect(countdown, findsNothing);
        expect(
          find.text(fixture.languageProvider.tr('waiting_for_auto_resume')),
          findsOneWidget,
        );
        expect(powerService.keepScreenOnCalls, equals([true]));

        await tester.tap(find.byType(BedtimeCanvasPage));
        await tester.pump();
        expect(countdown, findsOneWidget);
        expect(
          tester.widget<TargetCountdownBuilder>(countdown).target,
          fixture.timerService.autoResumeAt,
        );
        expect(powerService.keepScreenOnCalls, equals([true]));
        await tester.pump(const Duration(milliseconds: 400));
      },
    );
  });

  group('SettingsRepository SleepModeAutoTrigger', () {
    test('defaults to manual, persists, syncs, and resets', () async {
      final repository = SettingsRepository();
      expect(repository.sleepModeAutoTrigger, SleepModeAutoTrigger.manual);
      expect(
        repository.slice.state.sleepModeAutoTrigger,
        SleepModeAutoTrigger.manual,
      );

      await repository.setSleepModeAutoTrigger(
        SleepModeAutoTrigger.afterPlayback5min,
      );
      expect(
        repository.sleepModeAutoTrigger,
        SleepModeAutoTrigger.afterPlayback5min,
      );
      expect(
        repository.slice.state.sleepModeAutoTrigger,
        SleepModeAutoTrigger.afterPlayback5min,
      );

      await repository.resetPersistedState();
      expect(repository.sleepModeAutoTrigger, SleepModeAutoTrigger.manual);
      expect(
        repository.slice.state.sleepModeAutoTrigger,
        SleepModeAutoTrigger.manual,
      );
      await repository.dispose();
    });
  });

  group('MainScreen SleepModeAutoTrigger', () {
    late _RecordingBedtimePowerPlatformService powerService;
    late AppRuntimeWidgetTestFixture fixture;

    setUp(() {
      powerService = _RecordingBedtimePowerPlatformService();
      fixture = AppRuntimeWidgetTestFixture(powerPlatformService: powerService);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            nativePlaybackChannel,
            (_) async => <String, Object?>{'ok': true, 'value': null},
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
      MainScreen.sleepModeAutoTriggerDelay = const Duration(minutes: 5);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      MainScreen.sleepModeAutoTriggerDelay = const Duration(minutes: 5);
      fixture.dispose();
    });

    testWidgets(
      'automatically enters BedtimeCanvasPage after 5 min of playback',
      (tester) async {
        await tester.runAsync(
          () => fixture.settings.setSleepModeAutoTrigger(
            SleepModeAutoTrigger.afterPlayback5min,
          ),
        );

        final session = PlaybackSession(
          id: 'test-session-auto',
          currentTrackPath: '/music/test.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        fixture.playbackService.registerSession(session);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session],
          playingSessionCount: 1,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const MainScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 900));

        expect(find.byType(BedtimeCanvasPage), findsNothing);

        // Advance 4 minutes (not yet triggered)
        await tester.pump(const Duration(minutes: 4));
        expect(find.byType(BedtimeCanvasPage), findsNothing);

        // Advance remaining 1 minute + route transition
        await tester.pump(const Duration(minutes: 1));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(BedtimeCanvasPage), findsOneWidget);
      },
    );

    testWidgets('cancels auto-entry if playback is paused before 5 min', (
      tester,
    ) async {
      await tester.runAsync(
        () => fixture.settings.setSleepModeAutoTrigger(
          SleepModeAutoTrigger.afterPlayback5min,
        ),
      );

      final session = PlaybackSession(
        id: 'test-session-pause',
        currentTrackPath: '/music/test.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.8,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(session);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 1,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.pumpWidget(fixture.build(const MainScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));

      // Advance 2 minutes
      await tester.pump(const Duration(minutes: 2));

      // Pause playback
      session.state = const PlayerState(false, ProcessingState.ready);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      await tester.pump();

      // Advance another 4 minutes (total elapsed > 5 min, but paused)
      await tester.pump(const Duration(minutes: 4));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(BedtimeCanvasPage), findsNothing);
    });

    testWidgets(
      'automatically enters BedtimeCanvasPage after 5 min of countdown',
      (tester) async {
        await tester.runAsync(
          () => fixture.settings.setSleepModeAutoTrigger(
            SleepModeAutoTrigger.afterCountdown5min,
          ),
        );

        final session = PlaybackSession(
          id: 'test-session-countdown',
          currentTrackPath: '/music/test.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        fixture.playbackService.registerSession(session);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session],
          playingSessionCount: 1,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        fixture.timer.configureTimer(
          TimerMode.manual,
          const Duration(minutes: 30),
        );
        fixture.timer.startCountdown();

        await tester.pumpWidget(fixture.build(const MainScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 900));

        expect(find.byType(BedtimeCanvasPage), findsNothing);

        // Advance 4 minutes
        await tester.pump(const Duration(minutes: 4));
        expect(find.byType(BedtimeCanvasPage), findsNothing);

        // Advance remaining 1 minute + route transition
        await tester.pump(const Duration(minutes: 1));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(BedtimeCanvasPage), findsOneWidget);

        fixture.timer.cancelTimer();
        await tester.pump();
      },
    );

    testWidgets('countdown does not open sleep mode without playback', (
      tester,
    ) async {
      await tester.runAsync(
        () => fixture.settings.setSleepModeAutoTrigger(
          SleepModeAutoTrigger.afterCountdown5min,
        ),
      );
      fixture.timer.configureTimer(
        TimerMode.manual,
        const Duration(minutes: 30),
      );
      fixture.timer.startCountdown();

      await tester.pumpWidget(fixture.build(const MainScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump(const Duration(minutes: 6));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(BedtimeCanvasPage), findsNothing);
      fixture.timer.cancelTimer();
      await tester.pump();
    });

    testWidgets('video playback does not enable automatic sleep mode', (
      tester,
    ) async {
      await tester.runAsync(
        () => fixture.settings.setSleepModeAutoTrigger(
          SleepModeAutoTrigger.afterCountdown5min,
        ),
      );
      const videoPath = 'content://media/external/video/5';
      final video = MusicTrack(
        path: videoPath,
        displayName: 'Video',
        groupKey: '/videos',
        groupTitle: 'Videos',
        groupSubtitle: '',
        isSingle: true,
        isVideo: true,
      );
      fixture.library.addTracks(
        <MusicTrack>[video],
        persist: false,
      );
      final session = PlaybackSession(
        id: 'test-session-video',
        currentTrackPath: videoPath,
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.8,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(session);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 1,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      fixture.timer.configureTimer(
        TimerMode.manual,
        const Duration(minutes: 30),
      );
      fixture.timer.startCountdown();

      await tester.pumpWidget(fixture.build(const MainScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump(const Duration(minutes: 6));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(BedtimeCanvasPage), findsNothing);
      fixture.timer.cancelTimer();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
      'does not enter BedtimeCanvasPage when manual even after 5 min',
      (tester) async {
        await tester.runAsync(
          () => fixture.settings.setSleepModeAutoTrigger(
            SleepModeAutoTrigger.manual,
          ),
        );

        final session = PlaybackSession(
          id: 'test-session-manual',
          currentTrackPath: '/music/test.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 0.8,
          createdAt: DateTime(2026),
          state: const PlayerState(true, ProcessingState.ready),
        );
        fixture.playbackService.registerSession(session);
        fixture.playbackService.syncSlice(
          activeSessions: <PlaybackSession>[session],
          playingSessionCount: 1,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const MainScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 900));

        // Advance 6 minutes
        await tester.pump(const Duration(minutes: 6));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(BedtimeCanvasPage), findsNothing);
      },
    );
  });

  testWidgets('sleep mode button requires an actively playing session', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final session = PlaybackSession(
      id: 'test-session-manual-button',
      currentTrackPath: '/music/test.mp3',
      loopMode: SessionLoopMode.single,
      nonSingleLoopMode: SessionLoopMode.single,
      volume: 0.8,
      createdAt: DateTime(2026),
      state: const PlayerState(false, ProcessingState.ready),
    );
    fixture.playbackService.registerSession(session);
    void syncSession(int playingCount) {
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: playingCount,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
    }

    syncSession(0);
    await tester.pumpWidget(fixture.build(const PlaylistTab()));
    await tester.pump();
    final button = find.byKey(const ValueKey('playlist_sleep_canvas_button'));
    expect(tester.widget<IconButton>(button).onPressed, isNull);

    session.state = const PlayerState(true, ProcessingState.ready);
    session.currentTrackPath = '/music/test.mp4';
    syncSession(1);
    await tester.pump();
    expect(tester.widget<IconButton>(button).onPressed, isNull);

    session.currentTrackPath = 'content://media/external/file/6';
    syncSession(1);
    await tester.pump();
    expect(tester.widget<IconButton>(button).onPressed, isNull);

    const audioPath = 'content://media/external/audio/7';
    fixture.library.addTracks(
      <MusicTrack>[
        MusicTrack(
          path: audioPath,
          displayName: 'Audio',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        ),
      ],
      persist: false,
    );
    session.currentTrackPath = audioPath;
    syncSession(1);
    await tester.pump();
    expect(tester.widget<IconButton>(button).onPressed, isNotNull);

    session.state = const PlayerState(false, ProcessingState.ready);
    syncSession(0);
    await tester.tap(button);
    await tester.pump();
    expect(find.byType(BedtimeCanvasPage), findsNothing);

    session.state = const PlayerState(true, ProcessingState.ready);
    syncSession(1);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BedtimeCanvasPage), findsOneWidget);
  });

  testWidgets(
    'Windows does not show sleep mode button on PlaylistTab',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final session = PlaybackSession(
        id: 'test-session-manual-button',
        currentTrackPath: '/music/test.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.8,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
      );
      fixture.playbackService.registerSession(session);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 1,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.pumpWidget(fixture.build(const PlaylistTab()));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('playlist_sleep_canvas_button')),
        findsNothing,
      );
    },
    variant: kWindowsPlatform,
  );

  for (final viewport in const [Size(640, 320), Size(320, 240)]) {
    testWidgets(
      'short bedtime viewport ${viewport.width.toInt()}x${viewport.height.toInt()} preserves timer extension, subtitle toggle, and live subtitle',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = viewport;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final track = testMusicTrack(
          name: 'Compact Track',
          path: '/music/compact.mp3',
          groupKey: '/music',
          groupTitle: 'Music',
        );
        fixture.library.addTracks([track], persist: false);
        final subtitles = PlaybackSubtitleService(
          trackResolver: (_) => track,
          subtitleLoader: (_, _) async => SubtitleTrack(
            sourcePath: '/music/compact.lrc',
            cues: const [
              SubtitleCue(
                start: Duration.zero,
                end: Duration(seconds: 10),
                text: 'Compact Viewport Subtitle',
              ),
            ],
          ),
        );
        addTearDown(subtitles.dispose);
        final session = fixture.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        )
          ..state = const PlayerState(true, ProcessingState.ready)
          ..duration = const Duration(seconds: 10);
        fixture.playback.publishSessionState(session.id);

        fixture.timer.configureTimer(
          TimerMode.manual,
          const Duration(minutes: 10),
        );
        fixture.timer.startCountdown();
        final beforeRemaining = fixture.timer.state.remaining!;

        await tester.pumpWidget(
          fixture.build(
            const BedtimeCanvasPage(),
            subtitleService: subtitles,
          ),
        );
        await tester.pumpAndSettle();

        final extendButton = find.byKey(
          const ValueKey('bedtime_extend_timer_button'),
        );
        final subtitleToggle = find.byKey(
          const ValueKey('bedtime_subtitle_toggle_button'),
        );
        expect(extendButton, findsOneWidget);
        expect(subtitleToggle, findsOneWidget);

        // Extend timer by +15m and verify remaining increases.
        await tester.tap(extendButton);
        await tester.pumpAndSettle();
        expect(
          fixture.timer.state.remaining!.inSeconds,
          greaterThan(beforeRemaining.inSeconds + 800),
        );

        // Toggle subtitle preview on and verify live cue appears.
        await tester.tap(subtitleToggle);
        await tester.pumpAndSettle();
        expect(find.text('Compact Viewport Subtitle'), findsOneWidget);

        // Toggle subtitle preview off and verify cue hides cleanly.
        await tester.tap(subtitleToggle);
        await tester.pumpAndSettle();
        expect(find.text('Compact Viewport Subtitle'), findsNothing);
        fixture.timer.cancelTimer();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'bedtime live subtitle rebinds when the focused session advances tracks without aggregate state change',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final trackA = testMusicTrack(
        name: 'Track A',
        path: '/music/a.mp3',
        groupKey: '/music',
        groupTitle: 'Music',
      );
      final trackB = testMusicTrack(
        name: 'Track B',
        path: '/music/b.mp3',
        groupKey: '/music',
        groupTitle: 'Music',
      );
      final tracks = [trackA, trackB];
      final subtitles = PlaybackSubtitleService(
        trackResolver: (path) =>
            tracks.firstWhere((track) => track.path == path),
        subtitleLoader: (path, _) async => SubtitleTrack(
          sourcePath: '$path.lrc',
          cues: [
            SubtitleCue(
              start: Duration.zero,
              end: const Duration(seconds: 10),
              text: path == trackA.path
                  ? 'Subtitle From Track A'
                  : 'Subtitle From Track B',
            ),
          ],
        ),
      );
      addTearDown(subtitles.dispose);
      fixture.library.addTracks(tracks, persist: false);
      final session = fixture.playback.createTrackSession(
        trackA,
        customQueueTracks: tracks,
      )
        ..state = const PlayerState(true, ProcessingState.ready)
        ..duration = const Duration(seconds: 10);
      fixture.playback.publishSessionState(session.id);

      await tester.pumpWidget(
        fixture.build(
          const BedtimeCanvasPage(),
          subtitleService: subtitles,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('bedtime_subtitle_toggle_button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Subtitle From Track A'), findsOneWidget);

      // Advance the session to trackB while keeping aggregate playing flags unchanged.
      session.currentTrackPath = trackB.path;
      fixture.playback.publishSessionState(session.id);
      await tester.pumpAndSettle();
      expect(find.text('Subtitle From Track B'), findsOneWidget);
      expect(find.text('Subtitle From Track A'), findsNothing);
    },
  );
}
