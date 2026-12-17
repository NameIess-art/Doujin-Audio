import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/features/player/presentation/playback_position_ui_gate.dart';

PlaybackSession _session(String id) {
  return PlaybackSession(
    id: id,
    currentTrackPath: '/audio/$id.mp3',
    loopMode: SessionLoopMode.folderSequential,
    nonSingleLoopMode: SessionLoopMode.folderSequential,
    volume: 1,
    createdAt: DateTime(2026),
    state: const PlayerState(true, ProcessingState.ready),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('visible playback advances between samples and reanchors', (
    tester,
  ) async {
    final session = _session('animated')
      ..lastKnownPosition = const Duration(seconds: 5)
      ..duration = const Duration(seconds: 30);
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(session),
      animatePosition: true,
    );
    addTearDown(session.shutdown);
    addTearDown(gate.dispose);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(gate.displayPosition, const Duration(milliseconds: 5250));
    expect(gate.value.position, const Duration(seconds: 5));

    session.setOptimisticPosition(const Duration(milliseconds: 5100));
    await tester.pump();
    expect(gate.displayPosition, const Duration(milliseconds: 5100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(gate.displayPosition, const Duration(milliseconds: 5200));

    session.setOptimisticState(processingState: ProcessingState.buffering);
    gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
    await tester.pump(const Duration(milliseconds: 250));
    expect(gate.displayPosition, const Duration(milliseconds: 5100));

    session
      ..setOptimisticState(processingState: ProcessingState.ready)
      ..temporarySpeed = 2.0;
    gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(gate.displayPosition, const Duration(milliseconds: 5400));

    gate.positionAnimationEnabled = false;
    await tester.pump(const Duration(milliseconds: 200));
    expect(gate.displayPosition, const Duration(milliseconds: 5100));
    gate.positionAnimationEnabled = true;
    gate.tickerModeEnabled = false;
    await tester.pump(const Duration(milliseconds: 300));
    expect(gate.displayPosition, const Duration(milliseconds: 5100));
    gate.tickerModeEnabled = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(gate.displayPosition, const Duration(milliseconds: 5300));

    session
      ..currentTrackPath = '/audio/next.mp3'
      ..lastKnownPosition = Duration.zero;
    gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
    expect(gate.displayPosition, Duration.zero);
    session.setOptimisticState(playing: false);
    gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
    await tester.pump(const Duration(seconds: 1));
    expect(gate.displayPosition, Duration.zero);
  });

  testWidgets('resizing a progress track preserves sample age and expiry', (tester) async {
    final session = _session('resized')..duration = const Duration(seconds: 15);
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(session),
      animatePosition: true,
      animationStepResolution: 1000,
    );
    addTearDown(session.shutdown);
    addTearDown(gate.dispose);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    gate.animationStepResolution = 800;
    await tester.pump(const Duration(milliseconds: 200));
    expect(gate.displayPosition, const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 200));
    gate.animationStepResolution = 1200;
    await tester.pump(const Duration(milliseconds: 100));
    expect(gate.displayPosition, const Duration(milliseconds: 600));
  });

  testWidgets('ordinary progress keeps the long-track prediction timer', (
    tester,
  ) async {
    const duration = Duration(minutes: 12);
    final session = _session('long')..duration = duration;
    final intervals = <Duration>[];
    final gate = runZoned(
      () => PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        animatePosition: true,
        animationStepResolution: 1000,
      ),
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, interval, callback) {
          intervals.add(interval);
          return parent.createPeriodicTimer(zone, interval, callback);
        },
      ),
    );
    try {
      await tester.pump(const Duration(milliseconds: 500));
      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'long',
          position: Duration(milliseconds: 500),
          bufferedPosition: Duration(milliseconds: 500),
          nativeElapsedRealtimeMs: 500,
          duration: duration,
        ),
      );
      await tester.pump();
      expect(intervals, [const Duration(milliseconds: 720)]);

      session.setOptimisticPosition(const Duration(seconds: 30));
      await tester.pump();
      expect(gate.displayPosition, const Duration(seconds: 30));
      expect(intervals, List.filled(2, const Duration(milliseconds: 720)));

      session.setOptimisticState(playing: false);
      gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
      expect(gate.displayPosition, const Duration(seconds: 30));
    } finally {
      gate.dispose();
      await session.shutdown();
    }
  });

  for (final interval in [Duration.zero, const Duration(milliseconds: 32)]) {
    testWidgets(
      'one native sample publishes one complete snapshot ($interval)',
      (tester) async {
        final session = _session('one');
        final gate = PlaybackPositionUiGate(
          session: PlaybackSessionSnapshot.fromRuntime(session),
          minUpdateInterval: interval,
        );
        addTearDown(gate.dispose);
        addTearDown(session.shutdown);
        final published = <PlaybackPositionUiSnapshot>[];
        gate.addListener(() => published.add(gate.value));

        for (var second = 1; second <= 10; second++) {
          session.applyNativeProgress(
            NativePlaybackProgressUpdate(
              sessionId: session.id,
              position: Duration(seconds: second),
              duration: const Duration(minutes: 1),
              bufferedPosition: Duration(seconds: second + 5),
              nativeElapsedRealtimeMs: second * 1000,
            ),
          );
          await tester.pump();
          await tester.pump(interval);
          expect(published, hasLength(second));
          expect(
            published.last,
            PlaybackPositionUiSnapshot(
              position: Duration(seconds: second),
              duration: const Duration(minutes: 1),
              bufferedPosition: Duration(seconds: second + 5),
            ),
          );
          await tester.pump(const Duration(milliseconds: 500));
          expect(published, hasLength(second));
        }
      },
    );
  }

  testWidgets(
    'throttled progress returning to the published value emits nothing',
    (tester) async {
      final session = _session('one');
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
      );
      addTearDown(gate.dispose);
      addTearDown(session.shutdown);
      var notifications = 0;
      gate.addListener(() => notifications++);

      session.setOptimisticPosition(const Duration(seconds: 5));
      await tester.pump();
      expect(notifications, 1);
      session.setOptimisticPosition(const Duration(seconds: 7));
      await tester.pump();
      expect(notifications, 1);
      session.setOptimisticPosition(const Duration(seconds: 5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(notifications, 1);
      expect(gate.value.position, const Duration(seconds: 5));
    },
  );

  testWidgets('switching sessions invalidates a queued publication', (
    tester,
  ) async {
    final first = _session('one');
    final second = _session('two');
    second.setOptimisticPosition(const Duration(seconds: 20));
    await tester.pump();
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(first),
      minUpdateInterval: Duration.zero,
    );
    addTearDown(gate.dispose);
    addTearDown(first.shutdown);
    addTearDown(second.shutdown);
    final published = <Duration>[];
    gate.addListener(() => published.add(gate.value.position));

    first.setOptimisticPosition(const Duration(seconds: 5));
    scheduleMicrotask(
      () => gate.updateSession(PlaybackSessionSnapshot.fromRuntime(second)),
    );
    await tester.pump();
    expect(published, [const Duration(seconds: 20)]);
    await tester.pump(const Duration(milliseconds: 32));
    expect(published, hasLength(1));
  });

  testWidgets('disposing before a queued publication releases it', (
    tester,
  ) async {
    final session = _session('one');
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(session),
    );
    addTearDown(session.shutdown);
    var notifications = 0;
    gate.addListener(() => notifications++);
    session.setOptimisticPosition(const Duration(seconds: 5));
    scheduleMicrotask(gate.dispose);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(notifications, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'changing tracks flushes the reset snapshot before queued progress',
    (tester) async {
      final session = _session('one');
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
      );
      addTearDown(gate.dispose);
      addTearDown(session.shutdown);
      final published = <PlaybackPositionUiSnapshot>[];
      gate.addListener(() => published.add(gate.value));
      session.setOptimisticPosition(const Duration(seconds: 5));
      await tester.pump();
      published.clear();

      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration(seconds: 10),
          duration: Duration(minutes: 1),
          bufferedPosition: Duration(seconds: 15),
          nativeElapsedRealtimeMs: 10000,
        ),
      );
      scheduleMicrotask(() {
        session.currentTrackPath = '/audio/next.mp3';
        session.resetStreamsForNewTrack();
        gate.updateSession(PlaybackSessionSnapshot.fromRuntime(session));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(published, [
        const PlaybackPositionUiSnapshot(
          position: Duration.zero,
          duration: null,
          bufferedPosition: Duration.zero,
        ),
      ]);
    },
  );

  testWidgets(
    'throttles frequent position notifications but keeps latest value',
    (tester) async {
      final session = _session('one');
      final coordinator = UiInteractionCoordinator();
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        interactionCoordinator: coordinator,
        minUpdateInterval: const Duration(hours: 1),
      );
      addTearDown(coordinator.dispose);
      addTearDown(session.shutdown);

      var notifications = 0;
      gate.addListener(() => notifications++);

      session.setOptimisticPosition(const Duration(seconds: 1));
      await tester.pump();
      expect(notifications, 1);
      expect(gate.value.position, const Duration(seconds: 1));

      session.setOptimisticPosition(const Duration(seconds: 2));
      await tester.pump();
      expect(notifications, 1);
      expect(gate.value.position, const Duration(seconds: 2));
      gate.dispose();
    },
  );

  testWidgets(
    'defers progress while interacting and flushes latest when idle',
    (tester) async {
      final session = _session('one');
      final coordinator = UiInteractionCoordinator();
      final source = Object();
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        interactionCoordinator: coordinator,
        minUpdateInterval: Duration.zero,
      );
      addTearDown(gate.dispose);
      addTearDown(coordinator.dispose);
      addTearDown(session.shutdown);

      var notifications = 0;
      gate.addListener(() => notifications++);

      coordinator.beginInteraction(source);
      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration(seconds: 5),
          bufferedPosition: Duration(seconds: 7),
          duration: Duration(minutes: 1),
          nativeElapsedRealtimeMs: 5000,
        ),
      );
      await tester.pump();

      expect(notifications, 0);
      expect(gate.value.position, const Duration(seconds: 5));
      expect(gate.value.bufferedPosition, const Duration(seconds: 7));
      expect(gate.value.duration, const Duration(minutes: 1));

      coordinator.cancelInteraction(source);
      await tester.pump();
      expect(notifications, 1);
    },
  );

  testWidgets('flushes the latest throttled position after the interval', (
    tester,
  ) async {
    final session = _session('one');
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(session),
      minUpdateInterval: const Duration(milliseconds: 20),
    );
    addTearDown(gate.dispose);
    addTearDown(session.shutdown);

    var notifications = 0;
    gate.addListener(() => notifications++);

    session.setOptimisticPosition(const Duration(seconds: 1));
    await tester.pump();
    session.setOptimisticPosition(const Duration(seconds: 2));
    await tester.pump();

    expect(notifications, 1);
    expect(gate.value.position, const Duration(seconds: 2));

    await tester.pump(const Duration(milliseconds: 20));
    expect(notifications, 2);
    expect(gate.value.position, const Duration(seconds: 2));
  });

  testWidgets('forced interaction flush resets the throttle interval', (
    tester,
  ) async {
    final session = _session('one');
    final coordinator = UiInteractionCoordinator();
    final source = Object();
    final gate = PlaybackPositionUiGate(
      session: PlaybackSessionSnapshot.fromRuntime(session),
      interactionCoordinator: coordinator,
      minUpdateInterval: const Duration(milliseconds: 100),
    );
    addTearDown(gate.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(session.shutdown);

    var notifications = 0;
    gate.addListener(() => notifications++);

    session.setOptimisticPosition(const Duration(seconds: 1));
    await tester.pump();
    session.setOptimisticPosition(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 20));
    expect(notifications, 1);

    coordinator.beginInteraction(source);
    coordinator.cancelInteraction(source);
    await tester.pump();
    expect(notifications, 2);

    session.setOptimisticPosition(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 70));
    expect(notifications, 2);

    await tester.pump(const Duration(milliseconds: 20));
    expect(notifications, 3);
    expect(gate.value.position, const Duration(seconds: 3));
  });

  testWidgets(
    'ticker disabled coalesces updates and flushes latest on resume',
    (tester) async {
      final session = _session('one');
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        minUpdateInterval: Duration.zero,
      );
      addTearDown(gate.dispose);
      addTearDown(session.shutdown);

      var notifications = 0;
      gate.addListener(() => notifications++);

      gate.tickerModeEnabled = false;
      session.setOptimisticPosition(const Duration(seconds: 1));
      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration(seconds: 2),
          bufferedPosition: Duration(seconds: 8),
          duration: Duration(minutes: 1),
          nativeElapsedRealtimeMs: 2000,
        ),
      );
      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration(seconds: 3),
          bufferedPosition: Duration(seconds: 12),
          duration: Duration(minutes: 2),
          nativeElapsedRealtimeMs: 3000,
        ),
      );
      await tester.pump();

      expect(notifications, 0);
      expect(gate.value.position, const Duration(seconds: 3));
      expect(gate.value.bufferedPosition, const Duration(seconds: 12));
      expect(gate.value.duration, const Duration(minutes: 2));

      gate.tickerModeEnabled = true;
      await tester.pump();

      expect(notifications, 1);
      expect(gate.value.position, const Duration(seconds: 3));
    },
  );

  testWidgets(
    'can ignore buffered position updates for lightweight listeners',
    (tester) async {
      final session = _session('one');
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        minUpdateInterval: Duration.zero,
        includeBufferedPosition: false,
      );
      addTearDown(gate.dispose);
      addTearDown(session.shutdown);

      var notifications = 0;
      gate.addListener(() => notifications++);

      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration.zero,
          bufferedPosition: Duration(seconds: 8),
          nativeElapsedRealtimeMs: 2000,
        ),
      );
      await tester.pump();

      expect(notifications, 0);
      expect(gate.value.bufferedPosition, Duration.zero);

      session.applyNativeProgress(
        const NativePlaybackProgressUpdate(
          sessionId: 'one',
          position: Duration(seconds: 1),
          bufferedPosition: Duration(seconds: 8),
          nativeElapsedRealtimeMs: 3000,
        ),
      );
      await tester.pump();

      expect(notifications, 1);
      expect(gate.value.position, const Duration(seconds: 1));
      expect(gate.value.bufferedPosition, Duration.zero);
    },
  );

  test('subtitle cache only changes text when the active cue changes', () {
    final track = SubtitleTrack(
      sourcePath: '/audio/one.srt',
      cues: <SubtitleCue>[
        const SubtitleCue(
          start: Duration.zero,
          end: Duration(seconds: 5),
          text: 'first',
        ),
        const SubtitleCue(
          start: Duration(seconds: 5),
          end: Duration(seconds: 9),
          text: 'second',
        ),
      ],
    );
    final cache = SubtitleTextCache();

    expect(
      cache.resolve(
        trackPath: '/audio/one.mp3',
        position: const Duration(seconds: 1),
        track: track,
      ),
      'first',
    );
    expect(
      cache.resolve(
        trackPath: '/audio/one.mp3',
        position: const Duration(seconds: 4),
        track: track,
      ),
      'first',
    );
    expect(
      cache.resolve(
        trackPath: '/audio/one.mp3',
        position: const Duration(seconds: 5),
        track: track,
      ),
      'second',
    );
    expect(
      cache.resolve(
        trackPath: '/audio/one.mp3',
        position: const Duration(seconds: 10),
        track: track,
      ),
      isNull,
    );
  });

  testWidgets(
    'defers interaction-end notification to post-frame during persistentCallbacks',
    (tester) async {
      final session = _session('one');
      final coordinator = UiInteractionCoordinator(idleDelay: Duration.zero);
      final source = Object();
      final gate = PlaybackPositionUiGate(
        session: PlaybackSessionSnapshot.fromRuntime(session),
        interactionCoordinator: coordinator,
        minUpdateInterval: Duration.zero,
      );
      addTearDown(gate.dispose);
      addTearDown(coordinator.dispose);
      addTearDown(session.shutdown);

      final notificationPhases = <SchedulerPhase>[];
      gate.addListener(() {
        notificationPhases.add(SchedulerBinding.instance.schedulerPhase);
      });

      coordinator.beginInteraction(source);
      session.setOptimisticPosition(const Duration(seconds: 12));
      await tester.pump();
      expect(notificationPhases, isEmpty);

      var cancelDuringLayout = false;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (context, setState) {
              return ListenableBuilder(
                listenable: gate,
                builder: (context, _) => LayoutBuilder(
                  builder: (context, constraints) {
                    if (cancelDuringLayout) {
                      cancelDuringLayout = false;
                      coordinator.cancelInteraction(source);
                    }
                    return Text('${gate.value.position.inSeconds}');
                  },
                ),
              );
            },
          ),
        ),
      );

      cancelDuringLayout = true;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 300,
            child: ListenableBuilder(
              listenable: gate,
              builder: (context, _) => LayoutBuilder(
                builder: (context, constraints) {
                  if (cancelDuringLayout) {
                    cancelDuringLayout = false;
                    coordinator.cancelInteraction(source);
                  }
                  return Text('${gate.value.position.inSeconds}');
                },
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(notificationPhases, [SchedulerPhase.postFrameCallbacks]);
      await tester.pump();
      expect(find.text('12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
