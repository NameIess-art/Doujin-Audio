import 'support/app_runtime_test_fixture.dart';
import 'support/fake_platform_player.dart';
import 'package:media_kit/media_kit.dart' show Player;
import 'package:doujin_audio/app/application/audio_path_coordinator.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/windows_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/playback_time_segment_service.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('TimerFacade', () {
    testWidgets('wheel draft edits persist only the settled value', (
      tester,
    ) async {
      final preferences = await SharedPreferences.getInstance();
      final writes = <String>[];
      final timer = TimerFacade.create(
        preferencesLoader: () async =>
            _TrackingSharedPreferences(preferences, onSetString: writes.add),
      );
      addTearDown(timer.dispose);

      for (final minute in [31, 32, 33]) {
        timer.setTimerDraft(
          TimerMode.manual,
          Duration(minutes: minute),
          coalesce: true,
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(writes, isEmpty);
      await tester.pump(const Duration(milliseconds: 160));
      expect(writes, ['timer_settings_v1']);
      final encoded = preferences.getString(writes.single)!;
      expect(jsonDecode(encoded)['timerDraftDurationMs'], 33 * 60 * 1000);

      timer.setTimerDraft(
        TimerMode.trigger,
        const Duration(minutes: 34),
        coalesce: true,
      );
      await timer.flushTimerDraft();
      await tester.pump(const Duration(milliseconds: 160));
      expect(writes, hasLength(2));
      expect(
        jsonDecode(preferences.getString(writes.last)!)['timerDraftDurationMs'],
        34 * 60 * 1000,
      );
    });

    testWidgets(
      'ordinary countdown only writes fade at transitions and during fade',
      (tester) async {
        final service = TimerService();
        final multipliers = <double>[];
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
        );
        addTearDown(timer.dispose);
        _attachNoopRuntime(timer, applyFadeMultiplier: multipliers.add);
        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        timer.startCountdown();
        multipliers.clear();

        for (var tick = 0; tick < 3; tick++) {
          service.timerEndsAt = DateTime.now().add(Duration(minutes: 4 - tick));
          await tester.pump(const Duration(seconds: 1));
        }
        expect(multipliers, isEmpty);

        service.timerEndsAt = DateTime.now().add(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(multipliers, hasLength(1));
        expect(multipliers.single, inExclusiveRange(0.0, 1.0));
        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        expect(multipliers.last, 1.0);
        timer.startCountdown();
        timer.cancelTimer();
        expect(multipliers.last, 1.0);
      },
    );

    testWidgets('restored countdown resets fade once before ordinary ticks', (
      tester,
    ) async {
      final service = TimerService()
        ..timerMode = TimerMode.manual
        ..timerDuration = const Duration(minutes: 5)
        ..timerActive = true
        ..timerRemaining = const Duration(minutes: 5)
        ..timerEndsAt = DateTime.now().add(const Duration(minutes: 5));
      final multipliers = <double>[];
      final timer = TimerFacade.create(
        service: service,
        powerPlatformService: _RecordingPowerPlatformService(),
      );
      addTearDown(timer.dispose);
      _attachNoopRuntime(timer, applyFadeMultiplier: multipliers.add);
      timer.restoreCountdownTimer();
      expect(multipliers, [1.0]);
      service.timerEndsAt = DateTime.now().add(const Duration(minutes: 4));
      await tester.pump(const Duration(seconds: 1));
      expect(multipliers, [1.0]);
      timer.cancelTimer();
    });

    testWidgets('adding time replaces the native alarm and keeps ticking', (
      tester,
    ) async {
      final service = TimerService();
      final power = _RecordingPowerPlatformService();
      final timer = TimerFacade.create(
        service: service,
        powerPlatformService: power,
      );
      addTearDown(timer.dispose);
      _attachNoopRuntime(timer);
      timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
      timer.startCountdown();
      await tester.pump();
      final initialAlarm = power.timerSyncs.single;
      final originalEnd = service.timerEndsAt!;

      timer.extendCountdown(const Duration(minutes: 1));
      await tester.pump();

      final extendedAlarm = power.timerSyncs.last;
      expect(extendedAlarm['generation'], isNot(initialAlarm['generation']));
      expect(
        extendedAlarm['timerEndsAtWallClockMs'],
        originalEnd.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
      );
      service.timerEndsAt = DateTime.now().add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(service.timerRemaining, lessThan(const Duration(minutes: 6)));
      timer.cancelTimer();
    });

    for (final outcome in ['cancel', 'switch', 'complete']) {
      test('track stop suspends Flutter A-B seeks ($outcome)', () async {
        final player = FakePlatformPlayer();
        final bridge = WindowsPlaybackBridge(
          createPlayer: () => Player(platformPlayer: player),
        )..startListening();
        final graph = createTestRuntimeGraph(
          nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
        );
        addTearDown(graph.runtime.dispose);
        final prepared = await bridge.prepareSession(
          sessionId: 'loop',
          uri: Uri.parse('file:///C:/first.wav'),
          path: 'first.wav',
          title: 'first',
          autoPlay: true,
        );
        expect(prepared.isOk, isTrue, reason: prepared.errorOrNull);
        final session = PlaybackSession(
          id: 'loop',
          currentTrackPath: 'first.wav',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime.now(),
          state: const PlayerState(true, ProcessingState.ready),
        );
        graph.playback.registerSession(session);
        final segments = PlaybackTimeSegmentService(
          database: graph.playback.databaseRepository,
          playback: graph.playback,
          paths: AudioPathCoordinator(library: graph.library, playback: graph.playback),
        );
        addTearDown(segments.dispose);
        segments.setTempLoopRange(
          session.id,
          start: Duration.zero,
          end: const Duration(seconds: 5),
        );
        Future<void> setTrackStop(bool enabled) async {
          final result = await bridge.setStopAfterCurrentTrack(session.id, enabled);
          expect(result.isOk, isTrue, reason: result.errorOrNull);
          session.applyNativeSnapshot(result.valueOrNull!);
        }

        await setTrackStop(true);
        session.setOptimisticPosition(const Duration(seconds: 8));
        await Future<void>.delayed(Duration.zero);
        expect(session.position, const Duration(seconds: 8));
        expect(player.seeks, isEmpty);

        if (outcome == 'switch') {
          final next = await bridge.prepareSession(
            sessionId: session.id,
            uri: Uri.parse('file:///C:/second.wav'),
            path: 'second.wav',
            title: 'second',
            autoPlay: true,
          );
          session.applyNativeSnapshot(next.valueOrNull!);
        } else if (outcome == 'complete') {
          player.emitCompleted();
          await Future<void>.delayed(Duration.zero);
          session.applyNativeSnapshot((await bridge.snapshot()).valueOrNull!.sessions.single);
          expect(session.completedByTrackStop, isTrue);
        }
        await setTrackStop(false);
        session.setOptimisticPosition(const Duration(seconds: 9));
        await Future<void>.delayed(Duration.zero);
        expect(
          session.position,
          outcome == 'cancel' ? Duration.zero : const Duration(seconds: 9),
        );
      });
    }

    for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
      testWidgets(
        '$platform arms only the tracks playing at expiry and resumes after the last one',
        (tester) async {
          final service = TimerService();
          final power = _RecordingPowerPlatformService();
          final timer = TimerFacade.create(
            service: service,
            powerPlatformService: power,
          );
          final first = _TestSession('first');
          final second = _TestSession('second');
          final late = _TestSession('late');
          final commands = <(String, bool)>[];
          final fade = <double>[];
          final trackFade = <(String, double)>[];
          _attachNoopRuntime(
            timer,
            sessions: () => [first, second, late],
            applyFadeMultiplier: fade.add,
            applySessionFadeMultiplier: (id, value) =>
                trackFade.add((id, value)),
            setNativeTrackStop: (id, enabled) async {
              commands.add((id, enabled));
              return true;
            },
          );
          timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
          timer.setAutoResume(true, 7, 0);
          timer.setStopAfterCurrentTrack(true);
          await tester.pump();
          expect(timer.stopAfterCurrentTrack, isTrue);
          expect(service.timerWaitingForPlayback, isTrue);
          expect(power.timerSyncs.last['stopAfterCurrentTrack'], isTrue);
          expect(commands, isEmpty);

          first.requested = true;
          timer.maybeStartTriggerCountdown();
          first.currentTrackPath = 'next';
          second.requested = true;
          fade.clear();
          service.timerEndsAt = DateTime.now().add(const Duration(seconds: 5));
          await tester.pump(const Duration(seconds: 1));
          expect(commands, isEmpty);
          service.timerEndsAt = DateTime.now();
          await tester.pump(const Duration(seconds: 1));
          expect(commands, [('first', true), ('second', true)]);
          expect(fade, isEmpty);
          expect(service.autoResumeAt, isNull);

          late.requested = true;
          timer.applyTrackEndFade('first', 0.3);
          timer.applyTrackEndFade('late', 0.2);
          if (platform == TargetPlatform.windows) {
            await tester.pump(const Duration(milliseconds: 32));
            timer.applyTrackEndFade('first', 0.25);
            await tester.pump(const Duration(milliseconds: 32));
            timer.applyTrackEndFade('first', 0.2);
            expect(trackFade, isEmpty);
            await tester.pump(const Duration(milliseconds: 16));
            expect(trackFade, [('first', 0.2)]);
          } else {
            await tester.pump(Duration.zero);
            expect(trackFade, [('first', 0.3)]);
          }
          timer.applyTrackEndFade('first', 0.1);
          timer.applyTrackEndFade('first', 0.0);
          expect(trackFade.last, ('first', 0.0));
          final applied = trackFade.length;
          await tester.pump(const Duration(milliseconds: 80));
          expect(trackFade, hasLength(applied));
          timer.applyTrackEndFade('first', 1.0);
          expect(trackFade.last, ('first', 1.0));

          first.requested = false;
          first.completedByTrackStop = true;
          timer.reconcileTrackStopTargets();
          expect(service.pausedByTimerSessionIds, ['first']);
          expect(service.autoResumeAt, isNull);
          expect(timer.stopsAfterCurrentTrack('second'), isTrue);

          second.requested = false;
          second.completedByTrackStop = true;
          timer.reconcileTrackStopTargets();
          await tester.pump();
          expect(service.pausedByTimerSessionIds, ['first', 'second']);
          expect(service.autoResumeAt, isNotNull);
          expect(timer.stopAfterCurrentTrack, isFalse);
          expect(commands, [
            ('first', true),
            ('second', true),
            ('first', false),
            ('second', false),
          ]);
          timer.cancelTimer();
          await tester.pump();
          await timer.dispose();
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets('expiry without playback clears the track-end timer', (
      tester,
    ) async {
      final service = TimerService();
      final power = _RecordingPowerPlatformService();
      final timer = TimerFacade.create(
        service: service,
        powerPlatformService: power,
      );
      final calls = <bool>[];
      _attachNoopRuntime(
        timer,
        setNativeTrackStop: (_, enabled) async {
          calls.add(enabled);
          return true;
        },
      );
      timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
      timer.startCountdown();
      timer.setStopAfterCurrentTrack(true);
      service.timerEndsAt = DateTime.now();
      await tester.pump(const Duration(seconds: 1));

      expect(timer.stopAfterCurrentTrack, isFalse);
      expect(service.timerDuration, isNull);
      expect(service.pausedByTimerSessionIds, isEmpty);
      expect(service.autoResumeAt, isNull);
      expect(calls, isEmpty);
      await timer.dispose();
    });

    test(
      'Android refreshes the native timer after a track-end pause',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService()
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 5)
          ..timerRemaining = Duration.zero
          ..timerGeneration = 7
          ..stopAfterCurrentTrack = true;
        final power = _ControlledPowerPlatformService();
        final timer = _createTimer(service, power);

        timer.onNativePlaybackPaused();
        await power.nativeRuntimeReadStarted.future;
        power.nativeRuntime.complete(null);
        await Future<void>.delayed(Duration.zero);

        expect(timer.stopAfterCurrentTrack, isFalse);
        expect(service.timerDuration, isNull);
      },
    );

    for (final target in [TargetPlatform.android, TargetPlatform.windows]) {
      test(
        '$target manual confirmation synchronizes only the final timer',
        () async {
          debugDefaultTargetPlatformOverride = target;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final platform = _RecordingPowerPlatformService();
          final service = TimerService();
          final timer = TimerFacade.create(
            service: service,
            powerPlatformService: platform,
          );
          addTearDown(timer.dispose);
          _attachNoopRuntime(timer);

          timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
          timer.startCountdown();
          await timer.syncNativeAlarms();

          expect(platform.timerSyncs, hasLength(1));
          expect(
            platform.timerSyncs.single['timerEndsAtWallClockMs'],
            service.timerEndsAt!.millisecondsSinceEpoch,
          );
          expect(
            platform.timerSyncs.single['generation'],
            service.timerGeneration,
          );
        },
      );
    }

    test(
      'alarm changes wait for the previous native reply and send the latest state',
      () async {
        final platform = _RecordingPowerPlatformService();
        final gate = Completer<void>();
        platform.syncGate = gate;
        final timer = TimerFacade.create(powerPlatformService: platform);
        addTearDown(timer.dispose);
        _attachNoopRuntime(timer);
        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        timer.startCountdown();
        await Future<void>.delayed(Duration.zero);
        expect(platform.timerSyncs, hasLength(1));

        timer.setAutoResume(true, 8, 15);
        timer.cancelTimer();
        final finished = timer.syncNativeAlarms();
        await Future<void>.delayed(Duration.zero);
        expect(platform.timerSyncs, hasLength(1));
        gate.complete();
        await finished;

        expect(platform.timerSyncs, hasLength(2));
        expect(platform.timerSyncs.last['timerMode'], isNull);
        expect(platform.timerSyncs.last['timerEndsAtWallClockMs'], isNull);
        expect(platform.timerSyncs.last['autoResumeAtMs'], isNull);
      },
    );

    test(
      'Android auto-resume alarms wait for the paused definitions to flush',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final platform = _RecordingPowerPlatformService();
        final service = TimerService()
          ..timerGeneration = 7
          ..autoResumeAt = DateTime.now().add(const Duration(hours: 1))
          ..pausedByTimerSessionIds.addAll(['a', 'b']);
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final gate = Completer<void>();
        final flushed = <String>[];
        _attachNoopRuntime(
          timer,
          flushSessionPersistence: (id) async {
            flushed.add(id);
            if (id == 'a') await gate.future;
          },
        );
        final sync = timer.syncNativeAlarms();
        await Future<void>.delayed(Duration.zero);
        expect(flushed, ['a']);
        expect(platform.timerSyncs, isEmpty);
        gate.complete();
        await sync;
        expect(flushed, ['a', 'b']);
        expect(platform.timerSyncs.single['pausedSessionIds'], ['a', 'b']);
      },
    );

    test(
      'a changed timer invalidates an alarm blocked on cold persistence',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final platform = _RecordingPowerPlatformService();
        final service = TimerService()
          ..timerGeneration = 7
          ..autoResumeAt = DateTime.now().add(const Duration(hours: 1))
          ..pausedByTimerSessionIds.add('a');
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final gate = Completer<void>();
        _attachNoopRuntime(timer, flushSessionPersistence: (_) => gate.future);
        final sync = timer.syncNativeAlarms();
        await Future<void>.delayed(Duration.zero);
        timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
        await Future<void>.delayed(Duration.zero);
        gate.complete();
        await sync;
        expect(platform.timerSyncs, isNotEmpty);
        expect(
          platform.timerSyncs.every(
            (value) => value['generation'] == service.timerGeneration,
          ),
          true,
        );
        expect(
          platform.timerSyncs.every((value) => value['autoResumeAtMs'] == null),
          true,
        );
        expect(platform.timerSyncs.last['timerMode'], TimerMode.trigger.index);
      },
    );

    test(
      'Windows alarms do not register cold Android recovery definitions',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final platform = _RecordingPowerPlatformService();
        final service = TimerService()
          ..autoResumeAt = DateTime.now().add(const Duration(hours: 1))
          ..pausedByTimerSessionIds.add('a');
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final flushed = <String>[];
        _attachNoopRuntime(
          timer,
          flushSessionPersistence: (id) async => flushed.add(id),
        );
        await timer.syncNativeAlarms();
        expect(flushed, isEmpty);
        expect(platform.timerSyncs, hasLength(1));
      },
    );

    testWidgets(
      'Windows expiry and timer disposal survive a stalled Task Scheduler',
      (tester) async {
        const channel = MethodChannel('test/stalled_windows_alarm');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final reply = Completer<Object?>();
        messenger.setMockMethodCallHandler(channel, (_) => reply.future);
        addTearDown(() {
          reply.complete({'ok': true, 'value': null});
          messenger.setMockMethodCallHandler(channel, null);
        });
        final service = TimerService();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: PowerPlatformService(channel: channel),
        );
        final session = _TestSession('active')
          ..effectivePlaying = true
          ..requested = true;
        final paused = <String>[];
        timer.attachRuntime(
          hasPlayingSession: () => session.effectivePlaying,
          sessions: () => [session],
          pauseSession: (session) async {
            paused.add(session.id);
            return true;
          },
          activateAudioSession: () async => false,
          resumeSession: (_) async => false,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );

        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        timer.startCountdown();
        await tester.pump();
        service.timerEndsAt = DateTime.now();
        await tester.pump(const Duration(seconds: 1));
        expect(paused, ['active']);

        // The expired timer's wake-task removal follows the pending create.
        var disposed = false;
        final dispose = timer.dispose().then((_) => disposed = true);
        await tester.pump(const Duration(seconds: 2));
        expect(disposed, isFalse);
        await tester.pump(const Duration(seconds: 2));
        expect(disposed, isTrue);
        await dispose;
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'Windows expiry cancels a session still preparing for playback',
      (tester) async {
        final service = TimerService();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
        );
        addTearDown(timer.dispose);
        final session = PlaybackSession(
          id: 'preparing',
          currentTrackPath: 'https://example.com/audio.mp3',
          loopMode: SessionLoopMode.crossSequential,
          nonSingleLoopMode: SessionLoopMode.crossSequential,
          volume: 1,
          createdAt: DateTime.now(),
          state: const PlayerState(false, ProcessingState.idle),
        );
        addTearDown(session.shutdown);
        final paused = <String>[];
        timer.attachRuntime(
          hasPlayingSession: () => session.effectivePlaying,
          sessions: () => [session],
          pauseSession: (target) async {
            paused.add(target.id);
            target.invalidatePreparation();
            return true;
          },
          activateAudioSession: () async => false,
          resumeSession: (_) async => false,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );

        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        timer.startCountdown();
        await tester.pump();
        final preparation = session.beginPreparation(
          showLoading: true,
          autoPlay: true,
        );
        expect(session.playbackRequested, isTrue);
        expect(session.effectivePlaying, isFalse);
        service.timerEndsAt = DateTime.now();
        await tester.pump(const Duration(seconds: 1));

        expect(service.timerActive, isFalse);
        expect(paused, [session.id]);
        expect(session.isPreparationCurrent(preparation.generation), isFalse);
      },
      variant: kWindowsPlatform,
    );

    test('owns timer configuration, countdown, and cancellation', () async {
      final timerService = TimerService();
      final timer = TimerFacade.create(service: timerService);
      addTearDown(timer.dispose);
      var stateChanges = 0;
      final fadeMultipliers = <double>[];
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => const [],
        pauseSession: (_) async => false,
        activateAudioSession: () async => false,
        resumeSession: (_) async => false,
        onStateChanged: () {
          stateChanges++;
          timerService.syncSlice(isInitialized: true);
        },
        onRuntimeRestored: () {},
        applyFadeMultiplier: fadeMultipliers.add,
      );

      timer.configureTimer(TimerMode.trigger, const Duration(minutes: 10));
      await Future<void>.delayed(Duration.zero);

      expect(timerService.timerWaitingForPlayback, isTrue);
      expect(timer.state.duration, const Duration(minutes: 10));
      expect(timer.hasArmedRuntime, isTrue);

      timer.startCountdown();
      expect(timer.state.active, isTrue);
      expect(timerService.timerWaitingForPlayback, isFalse);

      timer.cancelTimer();
      await Future<void>.delayed(Duration.zero);

      expect(timer.state.duration, isNull);
      expect(timer.state.active, isFalse);
      expect(timer.hasArmedRuntime, isFalse);
      expect(fadeMultipliers, contains(1.0));
      expect(stateChanges, greaterThanOrEqualTo(3));
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.containsKey('timer_settings_v1'), isTrue);
      expect(preferences.containsKey('timer_runtime_v1'), isFalse);
    });

    test('starts trigger countdown when playback is already active', () {
      final timerService = TimerService();
      final timer = TimerFacade.create(service: timerService);
      addTearDown(timer.dispose);
      timer.attachRuntime(
        hasPlayingSession: () => true,
        sessions: () => const [],
        pauseSession: (_) async => false,
        activateAudioSession: () async => false,
        resumeSession: (_) async => false,
        onStateChanged: () {
          timerService.syncSlice(isInitialized: true);
        },
        onRuntimeRestored: () {},
        applyFadeMultiplier: (_) {},
      );

      timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));

      expect(timer.state.active, isTrue);
      expect(timerService.timerWaitingForPlayback, isFalse);
      expect(timerService.timerEndsAt, isNotNull);
    });

    test(
      'manual playback clears the completed timer pause before restarting',
      () async {
        final platform = _RecordingPowerPlatformService();
        final timerService = TimerService()
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 30)
          ..timerRemaining = Duration.zero
          ..pausedByTimerSessionIds.add('session-a');
        final timer = TimerFacade.create(
          service: timerService,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        _attachNoopRuntime(timer);

        await timer.clearTimerPauseForManualPlayback('session-a');

        expect(timerService.pausedByTimerSessionIds, isEmpty);
        expect(timerService.timerMode, isNull);
        expect(timerService.timerDuration, isNull);
        expect(timer.hasArmedRuntime, isFalse);
        expect(platform.timerSyncs, hasLength(1));
        expect(platform.timerSyncs.single['pausedSessionIds'], isEmpty);
        expect(platform.timerSyncs.single['timerMode'], isNull);
      },
    );

    test('retains overdue sessions when playback activation fails', () async {
      final timerService = TimerService();
      final timer = TimerFacade.create(
        service: timerService,
        powerPlatformService: PowerPlatformService(isAndroidOverride: false),
      );
      addTearDown(timer.dispose);
      var activationCount = 0;
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => const [],
        pauseSession: (_) async => false,
        activateAudioSession: () async {
          activationCount++;
          return false;
        },
        resumeSession: (_) async => false,
        onStateChanged: () {},
        onRuntimeRestored: () {},
        applyFadeMultiplier: (_) {},
      );
      timerService
        ..timerGeneration = 7
        ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 1))
        ..pausedByTimerSessionIds.add('session-a');

      timer.retryOverdueAutoResume();
      await Future<void>.delayed(Duration.zero);

      expect(activationCount, 1);
      expect(timerService.pausedByTimerSessionIds, <String>['session-a']);
      expect(timerService.autoResumeAt, isNotNull);
    });

    test('loads persisted settings and a pending trigger runtime', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'timer_settings_v1': json.encode(<String, Object>{
          'autoResumeEnabled': true,
          'autoResumeHour': 8,
          'autoResumeMinute': 15,
          'timerDraftMode': TimerMode.trigger.index,
          'timerDraftDurationMs': 45 * 60 * 1000,
        }),
        'timer_runtime_v1': json.encode(<String, Object>{
          'timerMode': TimerMode.trigger.index,
          'timerDurationMs': 10 * 60 * 1000,
          'timerWaitingForPlayback': true,
          'stopAfterCurrentTrack': true,
          'autoResumeEnabled': true,
          'autoResumeHour': 8,
          'autoResumeMinute': 15,
          'pausedSessionIds': <String>[],
          'generation': 4,
        }),
      });
      final timerService = TimerService();
      final timer = TimerFacade.create(service: timerService);
      addTearDown(timer.dispose);
      var restoreCount = 0;
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => const [],
        pauseSession: (_) async => false,
        activateAudioSession: () async => false,
        resumeSession: (_) async => false,
        onStateChanged: () {},
        onRuntimeRestored: () => restoreCount++,
        applyFadeMultiplier: (_) {},
      );

      await timer.loadPersistedState();
      await timer.loadRuntimeFromSystem();

      expect(timerService.autoResumeEnabled, isTrue);
      expect(timerService.autoResumeHour, 8);
      expect(timerService.autoResumeMinute, 15);
      expect(timerService.timerDraftMode, TimerMode.trigger);
      expect(timerService.timerDraftDuration, const Duration(minutes: 45));
      expect(timerService.timerMode, TimerMode.trigger);
      expect(timerService.timerDuration, const Duration(minutes: 10));
      expect(timerService.timerWaitingForPlayback, isTrue);
      expect(timer.stopAfterCurrentTrack, isTrue);
      expect(timerService.timerGeneration, 4);
      expect(restoreCount, 1);
    });

    for (final result in <TimerExecutionResult>[
      TimerExecutionResult.stale,
      TimerExecutionResult.failed,
    ]) {
      test('$result expiry keeps a newly configured timer', () async {
        final platform = _ControlledPowerPlatformService();
        final timerService = TimerService();
        var sessionReads = 0;
        final timer = _createTimer(
          timerService,
          platform,
          sessions: () {
            sessionReads++;
            return const [];
          },
        );

        timer.configureTimer(TimerMode.manual, const Duration(milliseconds: 1));
        timer.startCountdown();
        await platform.expiryStarted.future;

        timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
        final newGeneration = timerService.timerGeneration;
        platform.expiryResult.complete(result);
        await Future<void>.delayed(Duration.zero);

        _expectNewTimer(timerService, newGeneration);
        expect(platform.nativeRuntimeReads, 0);
        expect(sessionReads, 0);
        await _expectPersistedGeneration(newGeneration);
      });
    }

    test('stale auto resume keeps a newly configured timer', () async {
      final platform = _ControlledPowerPlatformService();
      final timerService = TimerService()
        ..timerGeneration = 7
        ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 1))
        ..pausedByTimerSessionIds.add('session-a');
      final timer = _createTimer(timerService, platform);

      timer.retryOverdueAutoResume();
      await platform.autoResumeStarted.future;
      timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
      final newGeneration = timerService.timerGeneration;
      platform.autoResumeResult.complete(TimerExecutionResult.stale);
      await Future<void>.delayed(Duration.zero);

      _expectNewTimer(timerService, newGeneration);
      expect(platform.nativeRuntimeReads, 0);
      await _expectPersistedGeneration(newGeneration);
    });

    test('auto resume preserves a native audio-focus retry', () async {
      final retryAt = DateTime.now().add(const Duration(seconds: 30));
      final platform = _ControlledPowerPlatformService()
        ..autoResumeResult.complete(TimerExecutionResult.executed)
        ..nativeRuntime.complete(<String, Object?>{
          'generation': 7,
          'autoResumeEnabled': true,
          'autoResumeAtMs': retryAt.millisecondsSinceEpoch,
          'pausedSessionIds': ['session-a'],
        });
      final timerService = TimerService()
        ..timerGeneration = 7
        ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 1))
        ..pausedByTimerSessionIds.add('session-a');
      final timer = _createTimer(timerService, platform);

      timer.retryOverdueAutoResume();
      await platform.nativeRuntimeReadStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(timerService.timerGeneration, 7);
      expect(
        timerService.autoResumeAt?.millisecondsSinceEpoch,
        retryAt.millisecondsSinceEpoch,
      );
      expect(timerService.pausedByTimerSessionIds, ['session-a']);
      expect(timerService.autoResumeTimer?.isActive, true);
      await _expectPersistedGeneration(7);
    });

    test('exhausted native auto-resume retries clear the runtime', () async {
      final platform = _ControlledPowerPlatformService()
        ..autoResumeResult.complete(TimerExecutionResult.executed)
        ..nativeRuntime.complete(<String, Object?>{
          'generation': 7,
          'autoResumeEnabled': false,
          'autoResumeAtMs': null,
          'pausedSessionIds': ['session-a'],
        });
      final service = TimerService()
        ..timerGeneration = 7
        ..autoResumeEnabled = true
        ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
        ..pausedByTimerSessionIds.add('session-a');
      final timer = _createTimer(service, platform);

      timer.retryOverdueAutoResume();
      await platform.nativeRuntimeReadStarted.future;
      await Future<void>.delayed(Duration.zero);

      expect(service.autoResumeEnabled, isFalse);
      expect(service.autoResumeAt, isNull);
      expect(service.pausedByTimerSessionIds, isEmpty);
      expect(timer.hasArmedRuntime, isFalse);
    });

    for (final enabled in [false, true]) {
      test('obsolete auto resume skips playback after changing settings '
          '(enabled: $enabled)', () async {
        final service = TimerService()
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
          ..pausedByTimerSessionIds.add('session-a');
        final platform = _ControlledPowerPlatformService()
          ..autoResumeResult.complete(TimerExecutionResult.failed);
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final activationStarted = Completer<void>();
        final activation = Completer<bool>();
        var resumed = 0;
        timer.attachRuntime(
          hasPlayingSession: () => false,
          sessions: () => [_TestSession('session-a')],
          pauseSession: (_) async => true,
          activateAudioSession: () {
            activationStarted.complete();
            return activation.future;
          },
          resumeSession: (_) async {
            resumed++;
            return true;
          },
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );

        timer.retryOverdueAutoResume();
        await activationStarted.future;
        timer.setAutoResume(enabled, 8, 30);
        final deadline = service.autoResumeAt;
        expect(deadline == null, !enabled);
        activation.complete(true);
        await Future<void>.delayed(Duration.zero);

        expect(resumed, 0);
        expect(service.autoResumeAt, deadline);
        expect(service.pausedByTimerSessionIds, ['session-a']);
      });
    }

    test(
      'a completed occurrence blocks a failed native action from playing locally',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final deadline = DateTime.now().subtract(const Duration(minutes: 1));
        final service = TimerService()
          ..timerGeneration = 7
          ..autoResumeAt = deadline
          ..pausedByTimerSessionIds.add('session-a');
        final platform = _ControlledPowerPlatformService()
          ..autoResumeResult.complete(TimerExecutionResult.failed);
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        var activations = 0;
        timer.attachRuntime(
          hasPlayingSession: () => false,
          sessions: () => const [],
          pauseSession: (_) async => false,
          activateAudioSession: () async {
            activations++;
            return true;
          },
          resumeSession: (_) async => true,
          hasCompletedAutoResume: (generation, at) async =>
              generation == 7 && at == deadline.millisecondsSinceEpoch,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );
        timer.retryOverdueAutoResume();
        await Future<void>.delayed(Duration.zero);
        expect(platform.autoResumeExecutions, 1);
        expect(activations, 0);
        expect(service.autoResumeAt, isNull);
      },
    );

    for (final startup in [true, false]) {
      test('completed Android auto resume is consumed on '
          '${startup ? "startup" : "foreground"}', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final deadline = DateTime.now().millisecondsSinceEpoch - 1000;
        final service = TimerService();
        final platform = _ControlledPowerPlatformService()
          ..nativeRuntime.complete(null)
          ..autoResumeResult.complete(TimerExecutionResult.stale);
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        _attachNoopRuntime(
          timer,
          hasCompletedAutoResume: (generation, at) async =>
              generation == 7 && at == deadline,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'timer_runtime_v1',
          jsonEncode({
            'generation': 7,
            'autoResumeAtMs': deadline,
            'autoResumeEnabled': true,
            'pausedSessionIds': ['session-a'],
          }),
        );
        if (startup) {
          await timer.loadRuntimeFromSystem();
        } else {
          service
            ..timerGeneration = 7
            ..autoResumeAt = DateTime.fromMillisecondsSinceEpoch(deadline)
            ..pausedByTimerSessionIds.add('session-a');
          await timer.syncRuntimeFromNative();
          timer.retryOverdueAutoResume();
        }
        expect(platform.autoResumeExecutions, 0);
        expect(service.pausedByTimerSessionIds, isEmpty);
        expect(service.autoResumeAt, isNull);
        expect(prefs.getString('timer_runtime_v1'), isNull);
      });
    }

    test(
      'overdue auto resume executes once while its native read is pending',
      () async {
        final deadline = DateTime.now().subtract(const Duration(minutes: 1));
        final service = TimerService()
          ..timerGeneration = 7
          ..autoResumeEnabled = true
          ..autoResumeAt = deadline
          ..pausedByTimerSessionIds.add('session-a');
        final platform = _ControlledPowerPlatformService()
          ..autoResumeResult.complete(TimerExecutionResult.executed);
        final timer = _createTimer(service, platform);

        timer.retryOverdueAutoResume();
        await platform.nativeRuntimeReadStarted.future;
        timer.retryOverdueAutoResume();
        expect(platform.autoResumeExecutions, 1);
        platform.nativeRuntime.complete(<String, Object?>{
          'generation': 7,
          'autoResumeEnabled': true,
          'autoResumeAtMs': deadline.millisecondsSinceEpoch,
          'pausedSessionIds': ['session-a'],
        });
        await Future<void>.delayed(Duration.zero);

        expect(platform.autoResumeExecutions, 1);
        expect(service.autoResumeAt, isNull);
      },
    );

    test(
      'late native auto-resume retry leaves a disabled timer disabled',
      () async {
        final service = TimerService()
          ..timerGeneration = 7
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
          ..pausedByTimerSessionIds.add('session-a');
        final platform = _ControlledPowerPlatformService()
          ..autoResumeResult.complete(TimerExecutionResult.executed);
        final timer = _createTimer(service, platform);

        timer.retryOverdueAutoResume();
        await platform.nativeRuntimeReadStarted.future;
        timer.setAutoResume(false, 8, 30);
        platform.nativeRuntime.complete(<String, Object?>{
          'generation': 7,
          'autoResumeEnabled': true,
          'autoResumeAtMs': DateTime.now()
              .add(const Duration(seconds: 30))
              .millisecondsSinceEpoch,
          'pausedSessionIds': ['session-a'],
        });
        await Future<void>.delayed(Duration.zero);

        expect(service.autoResumeEnabled, isFalse);
        expect(service.autoResumeAt, isNull);
        expect(service.pausedByTimerSessionIds, ['session-a']);
      },
    );

    for (final onlyCurrentGeneration in [false, true]) {
      test(
        'native reconciliation preserves an auto resume edit during the read '
        '(current generation only: $onlyCurrentGeneration)',
        () async {
          final oldDeadline = DateTime.now().add(const Duration(minutes: 5));
          final service = TimerService()
            ..timerGeneration = 7
            ..autoResumeEnabled = true
            ..autoResumeAt = oldDeadline
            ..pausedByTimerSessionIds.add('session-a');
          final platform = _ControlledPowerPlatformService();
          final timer = _createTimer(service, platform);

          final reconciliation = timer.syncRuntimeFromNative(
            onlyCurrentGeneration: onlyCurrentGeneration,
          );
          await platform.nativeRuntimeReadStarted.future;
          timer.setAutoResume(false, 8, 30);
          platform.nativeRuntime.complete(<String, Object?>{
            'generation': 7,
            'autoResumeEnabled': true,
            'autoResumeHour': 7,
            'autoResumeAtMs': oldDeadline.millisecondsSinceEpoch,
            'pausedSessionIds': ['session-a'],
          });
          await reconciliation;

          expect(service.autoResumeEnabled, isFalse);
          expect(service.autoResumeAt, isNull);
          expect(service.autoResumeHour, 8);
          expect(service.autoResumeMinute, 30);
        },
      );
    }

    test('expiry ignores a late native runtime', () async {
      final platform = _ControlledPowerPlatformService()
        ..expiryResult.complete(TimerExecutionResult.executed);
      final timerService = TimerService();
      final timer = _createTimer(timerService, platform);

      timer.configureTimer(TimerMode.manual, const Duration(milliseconds: 1));
      timer.startCountdown();
      await platform.nativeRuntimeReadStarted.future;
      timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
      final newGeneration = timerService.timerGeneration;
      platform.nativeRuntime.complete(<String, Object?>{
        'generation': newGeneration,
      });
      await Future<void>.delayed(Duration.zero);

      _expectNewTimer(timerService, newGeneration);
      await _expectPersistedGeneration(newGeneration);
    });

    test('stopAfterCurrentTrack toggles state and resets on cancel', () {
      final timerService = TimerService();
      final timer = TimerFacade.create(service: timerService);
      addTearDown(timer.dispose);
      var stateChanges = 0;
      final fadeMultipliers = <double>[];
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => const [],
        pauseSession: (_) async => false,
        activateAudioSession: () async => false,
        resumeSession: (_) async => false,
        onStateChanged: () {
          stateChanges++;
          timerService.syncSlice(isInitialized: true);
        },
        onRuntimeRestored: () {},
        applyFadeMultiplier: fadeMultipliers.add,
      );

      expect(timer.stopAfterCurrentTrack, isFalse);
      expect(timer.state.stopAfterCurrentTrack, isFalse);

      timer.setStopAfterCurrentTrack(true);
      expect(timer.stopAfterCurrentTrack, isTrue);
      expect(timer.state.stopAfterCurrentTrack, isTrue);
      expect(stateChanges, 1);

      timer.setStopAfterCurrentTrack(false);
      expect(timer.stopAfterCurrentTrack, isFalse);
      expect(timer.state.stopAfterCurrentTrack, isFalse);
      expect(fadeMultipliers, [1.0, 1.0]);

      timer.setStopAfterCurrentTrack(true);
      timer.cancelTimer();
      expect(timer.stopAfterCurrentTrack, isFalse);
      expect(timer.state.stopAfterCurrentTrack, isFalse);
    });

    for (final throws in [false, true]) {
      test(
        'failed auto-resume leaves other sessions audible (throws: $throws)',
        () async {
          final platform = _ControlledPowerPlatformService();
          final service = TimerService()
            ..autoResumeEnabled = true
            ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
            ..pausedByTimerSessionIds.add('paused');
          final timer = TimerFacade.create(
            service: service,
            powerPlatformService: platform,
          );
          addTearDown(timer.dispose);
          final globalFades = <double>[];
          final sessionFades = <(String, double)>[];
          final finished = Completer<void>();
          timer.attachRuntime(
            hasPlayingSession: () => true,
            sessions: () => [
              _TestSession('paused'),
              _TestSession('already-playing')..requested = true,
            ],
            pauseSession: (_) async => true,
            activateAudioSession: () async => true,
            resumeSession: (session) async {
              if (throws) throw StateError('Source unavailable');
              return false;
            },
            onStateChanged: () {
              if (!finished.isCompleted) finished.complete();
            },
            onRuntimeRestored: () {},
            applyFadeMultiplier: globalFades.add,
            applySessionFadeMultiplier: (id, value) =>
                sessionFades.add((id, value)),
          );
          platform.autoResumeResult.complete(TimerExecutionResult.failed);
          timer.retryOverdueAutoResume();
          await finished.future.timeout(const Duration(seconds: 1));
          expect(globalFades, isEmpty);
          expect(sessionFades, [('paused', 0.0), ('paused', 1.0)]);
          expect(service.pausedByTimerSessionIds, ['paused']);
        },
      );
    }

    test('auto-resume ramps fade multiplier from 0.0 to 1.0', () async {
      final platform = _ControlledPowerPlatformService();
      final timerService = TimerService()
        ..autoResumeEnabled = true
        ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
        ..pausedByTimerSessionIds.add('session-1');
      final timer = TimerFacade.create(
        service: timerService,
        powerPlatformService: platform,
        resumeFadeInDuration: const Duration(milliseconds: 250),
      );
      addTearDown(timer.dispose);

      final globalFades = <double>[];
      final fadeMultipliers = <double>[];
      final resumedSessions = <String>[];
      final session = _TestSession('session-1');

      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => [session],
        pauseSession: (_) async => true,
        activateAudioSession: () async => true,
        resumeSession: (s) async {
          resumedSessions.add(s.id);
          return true;
        },
        onStateChanged: () {},
        onRuntimeRestored: () {},
        applyFadeMultiplier: globalFades.add,
        applySessionFadeMultiplier: (id, value) {
          if (id == 'session-1') fadeMultipliers.add(value);
        },
      );

      platform.autoResumeResult.complete(TimerExecutionResult.failed);
      timer.retryOverdueAutoResume();

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(resumedSessions, contains('session-1'));
      expect(globalFades, isEmpty);
      expect(fadeMultipliers.first, 0.0);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(fadeMultipliers.last, 1.0);
      expect(fadeMultipliers.length, greaterThan(2));
    });

    test(
      'disabling stopAfterCurrentTrack after expiry exits expired state cleanly',
      () async {
        final service = TimerService()
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 5)
          ..timerRemaining = Duration.zero
          ..timerActive = false
          ..stopAfterCurrentTrack = true;
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
        );
        addTearDown(timer.dispose);
        _attachNoopRuntime(timer);

        timer.setStopAfterCurrentTrack(false);

        expect(service.stopAfterCurrentTrack, isFalse);
        expect(service.timerRemaining, isNull);
        expect(service.timerDuration, isNull);
        expect(service.timerMode, isNull);
      },
    );

    test(
      'Windows restore filters missing pausedSessionIds and deduplicates restored countdown sessions',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          SharedPreferences.setMockInitialValues(<String, Object>{
            'timer_runtime_v1': jsonEncode(<String, Object?>{
              'timerMode': TimerMode.manual.index,
              'timerDurationMs': 1000,
              'timerEndsAtWallClockMs': DateTime.now()
                  .subtract(const Duration(minutes: 5))
                  .millisecondsSinceEpoch,
              'timerWaitingForPlayback': false,
              'autoResumeEnabled': true,
              'autoResumeHour': 7,
              'autoResumeMinute': 0,
              'pausedSessionIds': <String>['live', 'live', 'stale'],
              'countdownSessionIds': <String>['live', 'stale'],
              'generation': 2,
            }),
          });
          final service = TimerService();
          final timer = TimerFacade.create(
            service: service,
            powerPlatformService: PowerPlatformService(
              isAndroidOverride: false,
            ),
          );
          addTearDown(timer.dispose);
          _attachNoopRuntime(timer, sessions: () => [_TestSession('live')]);

          await timer.loadRuntimeFromSystem();

          expect(service.pausedByTimerSessionIds, <String>['live']);
          await timer.clearTimerPauseForManualPlayback('live');
          expect(service.pausedByTimerSessionIds, isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    test(
      'detachRuntime clears setNativeTrackStop callback so detached handler is never invoked',
      () async {
        final service = TimerService();
        final platform = _RecordingPowerPlatformService();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final calls = <(String, bool)>[];
        final session = _TestSession('s1')..requested = true;
        _attachNoopRuntime(
          timer,
          sessions: () => [session],
          setNativeTrackStop: (id, enabled) async {
            calls.add((id, enabled));
            return true;
          },
        );

        timer.setStopAfterCurrentTrack(true);
        await timer.armTrackStopBeforePlayback(session);
        expect(calls, isEmpty);

        timer.detachRuntime();
        await timer.pendingTrackStopSync;
        final callsBefore = calls.length;

        // Re-arming after detach must use the noop callback, not the detached one.
        await timer.releaseTrackStopTarget('s1');
        expect(calls.length, callsBefore);
      },
    );

    test(
      'cancelling timer during auto-resume cold-prepare restores fade multiplier',
      () async {
        final service = TimerService()
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 1))
          ..pausedByTimerSessionIds.add('s1');
        final platform = _ControlledPowerPlatformService()
          ..autoResumeResult.complete(TimerExecutionResult.failed);
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
        );
        addTearDown(timer.dispose);
        final resumeStarted = Completer<void>();
        final resumeGate = Completer<bool>();
        final sessionFades = <(String, double)>[];
        timer.attachRuntime(
          hasPlayingSession: () => false,
          sessions: () => [_TestSession('s1')],
          pauseSession: (_) async => true,
          activateAudioSession: () async => true,
          resumeSession: (_) async {
            if (!resumeStarted.isCompleted) resumeStarted.complete();
            return resumeGate.future;
          },
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
          applySessionFadeMultiplier: (id, value) =>
              sessionFades.add((id, value)),
        );

        timer.retryOverdueAutoResume();
        await resumeStarted.future;
        timer.cancelTimer();
        resumeGate.complete(true);
        await Future<void>.delayed(Duration.zero);

        expect(sessionFades, contains(('s1', 1.0)));
      },
    );

    test('disabling auto resume restores audibility to a session already '
        'starting and skips the remaining sessions', () async {
      final service = TimerService()
        ..autoResumeEnabled = true
        ..autoResumeAt = DateTime.now().subtract(const Duration(minutes: 1))
        ..pausedByTimerSessionIds.addAll(['s1', 's2']);
      final platform = _ControlledPowerPlatformService()
        ..autoResumeResult.complete(TimerExecutionResult.failed);
      final timer = TimerFacade.create(
        service: service,
        powerPlatformService: platform,
      );
      addTearDown(timer.dispose);
      final resumeStarted = Completer<void>();
      final resumeGate = Completer<bool>();
      final attempted = <String>[];
      final sessionFades = <(String, double)>[];
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => [_TestSession('s1'), _TestSession('s2')],
        pauseSession: (_) async => true,
        activateAudioSession: () async => true,
        resumeSession: (session) {
          attempted.add(session.id);
          if (!resumeStarted.isCompleted) resumeStarted.complete();
          return resumeGate.future;
        },
        onStateChanged: () {},
        onRuntimeRestored: () {},
        applyFadeMultiplier: (_) {},
        applySessionFadeMultiplier: (id, value) =>
            sessionFades.add((id, value)),
      );

      timer.retryOverdueAutoResume();
      await resumeStarted.future;
      timer.setAutoResume(false, 8, 30);
      resumeGate.complete(true);
      await Future<void>.delayed(Duration.zero);

      expect(attempted, ['s1']);
      expect(sessionFades, [('s1', 0.0), ('s1', 1.0)]);
      expect(service.pausedByTimerSessionIds, ['s2']);
    });

    test(
      'configureTimer clears stale pausedByTimerSessionIds and persists draft in trigger mode',
      () async {
        final service = TimerService()
          ..pausedByTimerSessionIds.add('stale-session');
        final platform = _RecordingPowerPlatformService();
        final preferences = await SharedPreferences.getInstance();
        final settingsSaved = Completer<void>();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: platform,
          preferencesLoader: () async => _TrackingSharedPreferences(
            preferences,
            onSetString: (key) {
              if (key == 'timer_settings_v1' && !settingsSaved.isCompleted) {
                settingsSaved.complete();
              }
            },
          ),
        );
        addTearDown(timer.dispose);
        timer.attachRuntime(
          hasPlayingSession: () => true,
          sessions: () => const [],
          pauseSession: (_) async => false,
          activateAudioSession: () async => false,
          resumeSession: (_) async => false,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );

        timer.configureTimer(TimerMode.trigger, const Duration(minutes: 15));
        await settingsSaved.future.timeout(const Duration(seconds: 2));

        expect(service.pausedByTimerSessionIds, isEmpty);
        expect(service.timerActive, isTrue);

        // Enabling auto-resume after configureTimer must not arm an alarm for stale sessions.
        timer.setAutoResume(true, 8, 30);
        expect(service.autoResumeAt, isNull);

        // Draft mode and duration must have been persisted despite trigger-mode early return.
        final reloaded = TimerService();
        final reloadedFacade = TimerFacade.create(
          service: reloaded,
          powerPlatformService: platform,
        );
        addTearDown(reloadedFacade.dispose);
        await reloadedFacade.loadPersistedState();
        expect(reloaded.timerDraftMode, TimerMode.trigger);
        expect(reloaded.timerDraftDuration, const Duration(minutes: 15));
      },
    );

    for (final startup in [true, false]) {
      test('background resume finishes a stale countdown on '
          '${startup ? "startup" : "foreground"} without pausing', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService()
          ..timerGeneration = 17
          ..timerMode = TimerMode.trigger
          ..timerDraftMode = TimerMode.trigger
          ..timerDuration = const Duration(minutes: 5)
          ..timerEndsAt = DateTime.now().subtract(const Duration(hours: 1))
          ..timerActive = true
          ..autoResumeEnabled = true
          ..autoResumeHour = 9
          ..stopAfterCurrentTrack = true;
        final platform = _ControlledPowerPlatformService()
          ..nativeRuntime.complete({'completedGeneration': 17})
          ..expiryResult.complete(TimerExecutionResult.failed);
        final timer = _createTimer(service, platform);
        timer.setBackgroundMode(true);
        await timer.saveSettings();
        await timer.saveRuntime();
        if (startup) {
          await timer.resetPersistedState();
          service.timerGeneration = 0;
          await timer.loadPersistedState();
          await timer.loadRuntimeFromSystem();
        } else {
          await timer.syncRuntimeFromNative();
        }
        timer.setBackgroundMode(false);
        timer.retryOverdueAutoResume();
        await Future<void>.delayed(Duration.zero);

        expect(platform.expiryStarted.isCompleted, isFalse);
        expect(platform.autoResumeExecutions, 0);
        expect(timer.hasArmedRuntime, isFalse);
        expect(service.timerMode, isNull);
        expect(service.stopAfterCurrentTrack, isFalse);
        expect(service.autoResumeEnabled, isFalse);
        expect(service.autoResumeAt, isNull);
        expect(service.timerDraftMode, TimerMode.manual);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('timer_runtime_v1'), isNull);
        final settings = jsonDecode(prefs.getString('timer_settings_v1')!);
        expect(settings['autoResumeEnabled'], isFalse);
        expect(settings['autoResumeHour'], 7);
      });
    }

    test(
      'native completed generation prevents foreground timer fallback from re-pausing restarted playback',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService()
          ..timerMode = TimerMode.manual
          ..timerDuration = const Duration(minutes: 5)
          ..timerRemaining = const Duration(seconds: 1)
          ..timerEndsAt = DateTime.now().subtract(const Duration(seconds: 10))
          ..timerActive = true
          ..timerGeneration = 11;
        final platform = _ControlledPowerPlatformService()
          ..expiryResult.complete(TimerExecutionResult.stale);
        final timer = _createTimer(service, platform);
        final session = _TestSession('restarted')..requested = true;
        var paused = 0;
        timer.attachRuntime(
          hasPlayingSession: () => true,
          sessions: () => [session],
          pauseSession: (_) async {
            paused++;
            return true;
          },
          activateAudioSession: () async => true,
          resumeSession: (_) async => true,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );

        final sync = timer.syncRuntimeFromNative();
        await platform.nativeRuntimeReadStarted.future;
        platform.nativeRuntime.complete(<String, Object?>{
          'completedGeneration': 11,
        });
        await sync;

        expect(paused, 0);
        expect(service.timerActive, isFalse);
        expect(service.timerEndsAt, isNull);
      },
    );

    test(
      'auto-resume fade-in only mutes resumed sessions and preserves unrelated playing session volume',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService()
          ..timerGeneration = 4
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 5))
          ..pausedByTimerSessionIds.add('session-a');
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
          resumeFadeInDuration: const Duration(milliseconds: 250),
        );
        addTearDown(timer.dispose);
        final sessionA = _TestSession('session-a');
        final sessionB = _TestSession('session-b')..requested = true;
        final globalFades = <double>[];
        final sessionFades = <String, List<double>>{};
        timer.attachRuntime(
          hasPlayingSession: () => true,
          sessions: () => [sessionA, sessionB],
          pauseSession: (_) async => true,
          activateAudioSession: () async => true,
          resumeSession: (_) async => true,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: globalFades.add,
          applySessionFadeMultiplier: (id, value) {
            sessionFades.putIfAbsent(id, () => <double>[]).add(value);
          },
        );

        timer.retryOverdueAutoResume();
        await Future<void>.delayed(const Duration(milliseconds: 350));

        expect(service.autoResumeEnabled, isFalse);
        expect(timer.hasArmedRuntime, isFalse);
        expect(globalFades, isEmpty);
        expect(sessionFades['session-b'], isNull);
        expect(sessionFades['session-a'], isNotNull);
        expect(sessionFades['session-a']!.first, 0.0);
        expect(sessionFades['session-a']!.last, 1.0);
      },
    );

    test(
      'onNativePlaybackStarted starts trigger countdown when playback resumes from native controls',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
        );
        addTearDown(timer.dispose);
        _attachNoopRuntime(timer);

        timer.configureTimer(TimerMode.trigger, const Duration(minutes: 10));
        expect(service.timerWaitingForPlayback, isTrue);
        expect(service.timerActive, isFalse);

        timer.onNativePlaybackStarted();
        expect(service.timerWaitingForPlayback, isFalse);
        expect(service.timerActive, isTrue);
        expect(service.timerEndsAt, isNotNull);
      },
    );

    test(
      'resetRuntimeState respects restoreFadeMultiplier=false during active resume fade-in',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final service = TimerService()
          ..timerGeneration = 5
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().subtract(const Duration(seconds: 5))
          ..pausedByTimerSessionIds.add('session-fade');
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: _RecordingPowerPlatformService(),
          resumeFadeInDuration: const Duration(seconds: 5),
        );
        addTearDown(timer.dispose);
        final sessionFades = <double>[];
        timer.attachRuntime(
          hasPlayingSession: () => false,
          sessions: () => [_TestSession('session-fade')],
          pauseSession: (_) async => true,
          activateAudioSession: () async => true,
          resumeSession: (_) async => true,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
          applySessionFadeMultiplier: (id, value) {
            if (id == 'session-fade') sessionFades.add(value);
          },
        );

        timer.retryOverdueAutoResume();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(sessionFades, isNotEmpty);
        expect(sessionFades.first, 0.0);

        final countBeforeReset = sessionFades.length;
        timer.resetRuntimeState(restoreFadeMultiplier: false);
        expect(sessionFades.length, countBeforeReset);
        expect(sessionFades.last, lessThan(1.0));
      },
    );
  });
}

class _TestSession extends Fake implements PlaybackSession {
  _TestSession(this.id) : currentTrackPath = id;
  @override
  final String id;
  @override
  bool effectivePlaying = false;
  bool requested = false;
  @override
  bool get playbackRequested => requested;
  @override
  String currentTrackPath;
  @override
  bool completedByTrackStop = false;
  @override
  bool get nativeStopAfterCurrentTrack => true;
  @override
  bool get isLoading => false;
  @override
  String? get pendingNativeTrackPath => null;
}

void _attachNoopRuntime(
  TimerFacade timer, {
  List<PlaybackSession> Function()? sessions,
  Future<void> Function(String sessionId)? flushSessionPersistence,
  Future<bool?> Function(int, int)? hasCompletedAutoResume,
  void Function(double multiplier)? applyFadeMultiplier,
  void Function(String, double)? applySessionFadeMultiplier,
  Future<bool> Function(String, bool)? setNativeTrackStop,
}) {
  timer.attachRuntime(
    hasPlayingSession: () => false,
    sessions: sessions ?? () => const [],
    hasCompletedAutoResume: hasCompletedAutoResume,
    pauseSession: (_) async => false,
    activateAudioSession: () async => false,
    resumeSession: (_) async => false,
    onStateChanged: () {},
    onRuntimeRestored: () {},
    applyFadeMultiplier: applyFadeMultiplier ?? (_) {},
    flushSessionPersistence: flushSessionPersistence,
    applySessionFadeMultiplier: applySessionFadeMultiplier,
    setNativeTrackStop: setNativeTrackStop,
  );
}

TimerFacade _createTimer(
  TimerService service,
  _ControlledPowerPlatformService platform, {
  List<PlaybackSession> Function()? sessions,
}) {
  final timer = TimerFacade.create(
    service: service,
    powerPlatformService: platform,
  );
  addTearDown(timer.dispose);
  _attachNoopRuntime(timer, sessions: sessions);
  return timer;
}

void _expectNewTimer(TimerService service, int generation) {
  expect(service.timerGeneration, generation);
  expect(service.timerDuration, const Duration(minutes: 5));
  expect(service.timerWaitingForPlayback, isTrue);
}

Future<void> _expectPersistedGeneration(int generation) async {
  await Future<void>.delayed(const Duration(milliseconds: 20));
  final preferences = await SharedPreferences.getInstance();
  final runtime =
      json.decode(preferences.getString('timer_runtime_v1')!)
          as Map<String, dynamic>;
  expect(runtime['generation'], generation);
}

final class _ControlledPowerPlatformService extends PowerPlatformService {
  _ControlledPowerPlatformService() : super(isAndroidOverride: false);

  final expiryStarted = Completer<void>();
  final expiryResult = Completer<TimerExecutionResult>();
  final autoResumeStarted = Completer<void>();
  final autoResumeResult = Completer<TimerExecutionResult>();
  final nativeRuntimeReadStarted = Completer<void>();
  final nativeRuntime = Completer<Map<dynamic, dynamic>?>();
  var nativeRuntimeReads = 0;
  var autoResumeExecutions = 0;

  @override
  Future<TimerExecutionResult> executeTimerExpiredNow(int generation) {
    if (!expiryStarted.isCompleted) expiryStarted.complete();
    return expiryResult.future;
  }

  @override
  Future<TimerExecutionResult> executeAutoResumeNow(int generation) {
    autoResumeExecutions++;
    if (!autoResumeStarted.isCompleted) autoResumeStarted.complete();
    return autoResumeResult.future;
  }

  @override
  Future<Map<dynamic, dynamic>?> getNativeTimerRuntimeState() {
    nativeRuntimeReads++;
    if (!nativeRuntimeReadStarted.isCompleted) {
      nativeRuntimeReadStarted.complete();
    }
    return nativeRuntime.future;
  }
}

final class _TrackingSharedPreferences extends Fake
    implements SharedPreferences {
  _TrackingSharedPreferences(this._delegate, {required this.onSetString});

  final SharedPreferences _delegate;
  final void Function(String key) onSetString;

  @override
  String? getString(String key) => _delegate.getString(key);

  @override
  Future<bool> setString(String key, String value) async {
    final result = await _delegate.setString(key, value);
    onSetString(key);
    return result;
  }

  @override
  Future<bool> remove(String key) => _delegate.remove(key);
}

final class _RecordingPowerPlatformService extends PowerPlatformService {
  _RecordingPowerPlatformService() : super(isAndroidOverride: false);

  final List<Map<String, Object?>> timerSyncs = <Map<String, Object?>>[];
  Completer<void>? syncGate;

  @override
  Future<void> syncPlaybackTimerAlarms({
    required int? timerMode,
    required int? timerDurationMs,
    required bool timerWaitingForPlayback,
    required int? timerEndsAtWallClockMs,
    required bool autoResumeEnabled,
    required int autoResumeHour,
    required int autoResumeMinute,
    required int? autoResumeAtMs,
    required List<String> pausedSessionIds,
    required int generation,
    bool stopAfterCurrentTrack = false,
  }) async {
    timerSyncs.add(<String, Object?>{
      'timerMode': timerMode,
      'stopAfterCurrentTrack': stopAfterCurrentTrack,
      'timerEndsAtWallClockMs': timerEndsAtWallClockMs,
      'pausedSessionIds': List<String>.from(pausedSessionIds),
      'generation': generation,
      'autoResumeAtMs': autoResumeAtMs,
    });
    await syncGate?.future;
  }
}
