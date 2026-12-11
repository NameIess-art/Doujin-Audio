import 'support/test_playback_commands.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'support/test_persistence_repository.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_queue_resolver.dart';
import 'package:doujin_audio/features/player/application/windows_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';

void main() {
  for (final event in [
    'manual',
    'pause all',
    'queue advance during pause all',
    'partial pause failure',
    'resume command throws',
    'another target is removed during resume',
    'equivalent Windows paths',
    'equivalent Android document URIs',
    'device disconnect',
    'device disconnect during playback start',
  ]) {
    test('resume targets only the final pause event ($event)', () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      final a = _session('a');
      final b = _session('b');
      final c = _session('c');
      final (
        String Function(String)? libraryPath,
        String Function(String)? nativePath,
      ) = switch (event) {
        'equivalent Windows paths' => (
          (String id) => 'C:\\Tracks\\${id.toUpperCase()}.mp3',
          (String id) => 'c:/tracks/$id.mp3',
        ),
        'equivalent Android document URIs' => (
          (String id) =>
              'content://com.android.externalstorage.documents/tree/primary%3AMusic::$id.mp3',
          (String id) =>
              'content://com.android.externalstorage.documents/document/primary%3AMusic%2F$id.mp3',
        ),
        _ => (null, null),
      };
      if (libraryPath != null) {
        b.currentTrackPath = libraryPath(b.id);
        c.currentTrackPath = libraryPath(c.id);
      }
      for (final session in [a, b, c]) {
        session
          ..lastKnownPosition = const Duration(seconds: 12)
          ..setOptimisticState(
            playing: true,
            processingState: ProcessingState.ready,
          );
        playback.registerSession(session);
      }
      final started = <String>[];
      var failC = switch (event) {
        'pause all' ||
        'resume command throws' ||
        'another target is removed during resume' => true,
        _ => false,
      };
      final resumeGate = Completer<void>();
      final partialResume = failC;
      playback.attachPlaybackCommands(
        prepareSession:
            (
              _, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async => throw StateError(
              'a paused loaded session should resume in place',
            ),
        pauseSession: (session) async {
          session.confirmPaused();
        },
        startSession: (session, {required shouldStartTriggerCountdown}) async {
          expect(session.position, const Duration(seconds: 12));
          started.add(session.id);
          if (session == c && failC) {
            if (event == 'resume command throws') {
              throw StateError('start failed');
            }
            if (event == 'another target is removed during resume') {
              await resumeGate.future;
            }
            return false;
          }
          session.setOptimisticState(playing: true);
          return true;
        },
        resolveAdvance: (_, {required forward}) => null,
        hasAdjacent: (_, {required forward}) => false,
      );

      NativePlaybackSnapshot paused(PlaybackSession session) =>
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: session.currentTrackPath,
            playing: false,
            playWhenReady: false,
            processingState: 'ready',
            position: session.position,
            bufferedPosition: session.position,
            volume: 1,
            boostGain: 1,
            channelSwapEnabled: false,
          );

      await playback.toggleSessionPlayPause(a.id);
      expect(playback.canResumeLastPlayback, isFalse);
      switch (event) {
        case 'manual':
          await playback.toggleSessionPlayPause(b.id);
          await playback.toggleSessionPlayPause(c.id);
          a.beginTransportCommand(commandId: 1, playing: false);
          a.confirmPaused();
          final stale = paused(a).copyWith(transportCommandId: 0);
          playback.applyNativeSnapshot(
            stale.copyWith(resumePauseBatch: [stale]),
            hasLibraryTrack: (_) => false,
          );
        case 'pause all':
        case 'queue advance during pause all':
        case 'partial pause failure':
        case 'resume command throws':
        case 'another target is removed during resume':
        case 'equivalent Windows paths':
        case 'equivalent Android document URIs':
          native.failPauseAll = event == 'partial pause failure';
          native.snapshotResponse = NativeSuccess(
            NativePlaybackBundleSnapshot(
              sessions: [
                paused(a),
                paused(b).copyWith(
                  path: event == 'queue advance during pause all'
                      ? '/tracks/next.mp3'
                      : nativePath?.call(b.id),
                ),
                paused(c).copyWith(path: nativePath?.call(c.id)),
              ],
            ),
          );
          expect(await playback.pauseAllSessions(), !native.failPauseAll);
          native.failPauseAll = true;
          expect(await playback.pauseAllSessions(), isFalse);
        case 'device disconnect':
        case 'device disconnect during playback start':
          if (event == 'device disconnect during playback start') {
            b.setOptimisticState(playing: false);
            b.beginTransportCommand(commandId: 1, playing: true);
            expect(b.effectivePlaying, isTrue);
          }
          final pausedB = paused(
            b,
          ).copyWith(transportCommandId: b.transportCommandId);
          final pausedC = paused(
            c,
          ).copyWith(transportCommandId: c.transportCommandId);
          playback.applyNativeSnapshot(pausedB, hasLibraryTrack: (_) => false);
          playback.applyNativeSnapshot(pausedC, hasLibraryTrack: (_) => false);
          playback.applyNativeSnapshot(
            pausedC.copyWith(resumePauseBatch: [pausedB, pausedC]),
            hasLibraryTrack: (_) => false,
          );
          expect(b.effectivePlaying, isFalse);
          expect(b.playbackRequested, isFalse);
      }

      expect(playback.canResumeLastPlayback, isTrue);
      final resume = playback.resumeLastPlayback();
      expect(playback.resumeLastPlayback(), same(resume));
      if (event == 'another target is removed during resume') {
        expect(await playback.removeSession(b.id), isTrue);
        resumeGate.complete();
      }
      expect(await resume, !partialResume);
      expect(started, event == 'manual' ? ['c'] : ['b', 'c']);
      if (event == 'another target is removed during resume') {
        await playback.toggleSessionPlayPause(a.id);
        await playback.toggleSessionPlayPause(a.id);
        failC = false;
        expect(await playback.resumeLastPlayback(), isTrue);
        expect(started, ['b', 'c', 'a', 'a', 'c']);
      } else if (failC) {
        expect(playback.canResumeLastPlayback, isFalse);
        await playback.toggleSessionPlayPause(b.id);
        failC = false;
        expect(await playback.resumeLastPlayback(), isTrue);
        expect(started, ['b', 'c', 'b', 'c']);
      }
      expect(playback.canResumeLastPlayback, isFalse);
    });
  }

  test(
    'concurrent global pauses preserve the pending playback target',
    () async {
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository: TestPersistenceRepository(),
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      addTearDown(playback.dispose);
      final session = _session('pending')
        ..beginPreparation(showLoading: true, autoPlay: true);
      playback.registerSession(session);

      final first = playback.pauseAllSessions();
      final duplicate = playback.pauseAllSessions();
      expect(await Future.wait([first, duplicate]), [true, true]);
      expect(playback.canResumeLastPlayback, isTrue);
      expect(native.pauseAllCount, 1);
    },
  );

  group('offset seek loading delay', () {
    late LibraryFacade library;
    late _RecordingNativePlaybackRepository native;
    late PlaybackFacade playback;
    late PlaybackSession session;

    setUp(() {
      library = _createLibraryFacade();
      native = _RecordingNativePlaybackRepository();
      playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      session = _session('offset-loading')
        ..loadedPath = '/tracks/offset-loading.mp3'
        ..lastKnownPosition = const Duration(seconds: 20)
        ..duration = const Duration(seconds: 100)
        ..setOptimisticState(
          playing: true,
          processingState: ProcessingState.ready,
        );
      playback.registerSession(session);
    });

    tearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    void applyProcessingState(String state) {
      playback.applyNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: session.currentTrackPath,
          playing: state == 'ready',
          playWhenReady: true,
          processingState: state,
          position: session.position,
          bufferedPosition: session.position,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
        ),
        hasLibraryTrack: (_) => false,
      );
    }

    for (final seconds in [-5, 5]) {
      testWidgets('$seconds seconds waits 400 ms while buffering', (
        tester,
      ) async {
        final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
        native.seekGate = gate;
        final seek = playback.seekSessionByOffset(
          session.id,
          Duration(seconds: seconds),
        );
        expect(native.seekPositions, [Duration(seconds: 20 + seconds)]);
        applyProcessingState('buffering');
        expect(session.isPlaybackLoading, isFalse);

        gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
        await seek;
        await tester.pump(const Duration(milliseconds: 399));
        expect(session.isPlaybackLoading, isFalse);
        await tester.pump(const Duration(milliseconds: 1));
        expect(session.isPlaybackLoading, isTrue);

        applyProcessingState('ready');
        expect(session.isPlaybackLoading, isFalse);
      });
    }

    testWidgets('short buffering never publishes visible loading', (
      tester,
    ) async {
      final publishedLoading = <bool>[];
      session.subscriptions.add(
        session.stateTransitionStream.listen((_) {
          publishedLoading.add(session.isPlaybackLoading);
        }),
      );
      await playback.seekSessionByOffset(
        session.id,
        const Duration(seconds: 5),
      );
      applyProcessingState('buffering');
      await tester.pump(const Duration(milliseconds: 399));
      applyProcessingState('ready');
      await tester.pump(const Duration(milliseconds: 1));

      expect(session.isPlaybackLoading, isFalse);
      expect(publishedLoading, isNotEmpty);
      expect(publishedLoading, everyElement(isFalse));
    });

    testWidgets('repeated offset seeks hide loading and restart the delay', (
      tester,
    ) async {
      await playback.seekSessionByOffset(
        session.id,
        const Duration(seconds: 5),
      );
      applyProcessingState('buffering');
      await tester.pump(const Duration(milliseconds: 400));
      expect(session.isPlaybackLoading, isTrue);

      await playback.seekSessionByOffset(
        session.id,
        const Duration(seconds: -5),
      );
      expect(session.isPlaybackLoading, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      await playback.seekSessionByOffset(
        session.id,
        const Duration(seconds: 5),
      );
      await tester.pump(const Duration(milliseconds: 399));
      expect(session.isPlaybackLoading, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(session.isPlaybackLoading, isTrue);
      expect(native.seekPositions, [
        const Duration(seconds: 25),
        const Duration(seconds: 20),
        const Duration(seconds: 25),
      ]);
    });
  });

  test(
    'dispose releases the native repository when session cancellation fails',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final source = StreamController<void>(
        onCancel: () => Future<void>.error(StateError('cancel failed')),
      );
      final session = _session('failing')
        ..subscriptions.add(source.stream.listen((_) {}));
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
        service: PlaybackSessionService(),
      )..registerSession(session);

      await expectLater(playback.dispose(), throwsStateError);

      expect(native.disposeCount, 1);
      await source.close();
      await library.dispose();
    },
  );

  test('PlaybackFacade owns session registration and reorder commands', () {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    final first = _session('first');
    final second = _session('second');
    addTearDown(() async {
      await first.shutdown();
      await second.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    final registered = <String>[];
    var reorderCount = 0;
    playback.attachSessionRuntime(
      onSessionRegistered: (session) => registered.add(session.id),
      onSessionsReordered: () => reorderCount++,
      onSessionStateChanged: () {},
    );

    playback
      ..registerSession(first)
      ..registerSession(second);

    expect(registered, <String>['first', 'second']);
    expect(playback.activeSessions.map((session) => session.id), <String>[
      'second',
      'first',
    ]);

    playback.reorderSessions(0, 2);
    expect(playback.activeSessions.map((session) => session.id), <String>[
      'first',
      'second',
    ]);
    expect(reorderCount, 1);

    playback.reorderSessions(-1, 0);
    expect(reorderCount, 1);
  });

  test('PlaybackFacade owns pause and session removal lifecycle', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });
    final first = _session('first')
      ..loadedPath = '/tracks/first.mp3'
      ..setOptimisticState(playing: true)
      ..beginPreparation(showLoading: true, autoPlay: true);
    final second = _session('second')..setOptimisticState(playing: true);
    final removed = <String>[];
    var stateChanges = 0;
    var runtimeChanges = 0;
    var settingsChanges = 0;
    final positionChanges = <Duration>[];
    playback.attachSessionRuntime(
      onSessionRegistered: (_) {},
      onSessionsRemoved: (sessions) {
        removed.addAll(sessions.map((session) => session.id));
      },
      onSessionsReordered: () {},
      onSessionStateChanged: () => stateChanges++,
      onRuntimeStateChanged: () => runtimeChanges++,
      onSessionPositionChanged: (session, position) {
        positionChanges.add(position);
      },
      onSessionSettingsChanged: () => settingsChanges++,
    );
    playback
      ..registerSession(first)
      ..registerSession(second);

    await playback.pauseAllSessions();

    expect(first.state.playing, isFalse);
    expect(first.isLoading, isFalse);
    expect(first.isPlaybackStarting, isFalse);
    expect(second.state.playing, isFalse);
    expect(native.pauseAllCount, 1);
    expect(stateChanges, 1);
    expect(runtimeChanges, 1);

    await playback.seekSession(first.id, const Duration(seconds: 17));

    expect(first.position, const Duration(seconds: 17));
    expect(first.lastPersistedPositionBucket, 3);
    expect(native.seekPositions, isEmpty);
    expect(first.loadedPath, isNull);
    expect(positionChanges, <Duration>[const Duration(seconds: 17)]);

    await playback.seekSessionByOffset(first.id, const Duration(seconds: 5));
    expect(first.position, const Duration(seconds: 22));

    await playback.seekSessionByOffset(first.id, const Duration(seconds: -5));
    expect(first.position, const Duration(seconds: 17));

    // Parameter delivery to a newly loaded runtime remains covered separately
    // from the cold seek behavior after global pause.
    first.loadedPath = first.currentTrackPath;
    await playback.setSessionVolume(first.id, 1.75, persist: false);
    await playback.setSessionVolume(first.id, 1.75);
    await playback.setSessionSpeed(first.id, 1.6, persist: false);

    expect(first.volume, 1.75);
    expect(native.volumeUpdates, <double>[1.75, 1.75]);
    expect(first.speed, 1.5);
    expect(native.speedUpdates, <double>[1.5]);
    expect(settingsChanges, 1);

    native.failSpeed = true;
    await playback.setSessionSpeed(first.id, 2, persist: false);

    expect(first.speed, 1.5);
    expect(settingsChanges, 3);

    await playback.removeSession(first.id);

    expect(playback.sessionById(first.id), isNull);
    expect(native.removedSessionIds, <String>[first.id]);
    expect(removed, <String>[first.id]);
    expect(stateChanges, 3);
    expect(runtimeChanges, 2);

    await playback.clearAllSessions();

    expect(playback.sessions, isEmpty);
    expect(native.clearAllCount, 1);
    expect(removed, <String>[first.id, second.id]);
    expect(stateChanges, 4);
    expect(runtimeChanges, 3);
  });

  test(
    'native pause failure keeps playback and cancels old preparation',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository()..failPauseAll = true;
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      final session = _session('pause-failure')
        ..setOptimisticState(playing: true)
        ..beginPreparation(showLoading: true, autoPlay: true);
      playback.registerSession(session);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      final paused = await playback.pauseAllSessions();

      expect(paused, isFalse);
      expect(session.state.playing, isTrue);
      expect(session.isLoading, isFalse);
      expect(session.isPlaybackStarting, isFalse);
    },
  );

  test('native volume failure restores the previous session volume', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository()..failVolume = true;
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('volume-failure')
      ..loadedPath = '/tracks/volume-failure.mp3';
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });
    playback.registerSession(session);

    final changed = await playback.setSessionVolume(session.id, 1.8);

    expect(changed, isFalse);
    expect(session.volume, 1.0);
    expect(native.volumeUpdates, <double>[1.8]);
  });

  test(
    'older failed volume command cannot roll back a newer selection',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      final session = _session('volume-race')
        ..loadedPath = '/tracks/volume-race.mp3';
      playback.registerSession(session);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      final firstResponse = Completer<NativeResult<NativePlaybackSnapshot>>();
      native.volumeGate = firstResponse;
      final firstChange = playback.setSessionVolume(session.id, 0.7);
      native.volumeGate = null;
      final secondChange = playback.setSessionVolume(session.id, 0.8);
      expect(session.volume, 0.8);
      expect(native.volumeUpdates, <double>[0.7]);

      firstResponse.complete(
        const NativeFailure<NativePlaybackSnapshot>('older request failed'),
      );
      expect(await firstChange, isFalse);
      expect(await secondChange, isTrue);
      expect(native.volumeUpdates, <double>[0.7, 0.8]);
      expect(session.volume, 0.8);
      expect(session.pendingVolume, 0.8);
    },
  );

  test('a stale native snapshot cannot undo a pending volume change', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('volume-snapshot-race')
      ..loadedPath = '/tracks/volume-snapshot-race.mp3';
    playback.registerSession(session);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    final response = Completer<NativeResult<NativePlaybackSnapshot>>();
    native.volumeGate = response;
    final change = playback.setSessionVolume(session.id, 0.8);
    expect(session.volume, 0.8);

    NativePlaybackSnapshot snapshot(double volume) => NativePlaybackSnapshot(
      sessionId: session.id,
      playing: false,
      playWhenReady: false,
      processingState: 'ready',
      position: Duration.zero,
      bufferedPosition: Duration.zero,
      volume: volume,
      boostGain: 1,
      channelSwapEnabled: false,
    );

    playback.applyNativeSnapshot(snapshot(1), hasLibraryTrack: (_) => false);
    expect(session.volume, 0.8);
    response.complete(NativeSuccess<NativePlaybackSnapshot>(snapshot(0.8)));
    expect(await change, isTrue);
    playback.applyNativeSnapshot(snapshot(1), hasLibraryTrack: (_) => false);
    expect(session.volume, 0.8);
    playback.applyNativeSnapshot(snapshot(0.8), hasLibraryTrack: (_) => false);
    expect(session.pendingVolume, isNull);
    playback.applyNativeSnapshot(snapshot(0.6), hasLibraryTrack: (_) => false);
    expect(session.volume, 0.6);
  });

  for (final firstSucceeds in [false, true]) {
    for (final secondSucceeds in [false, true]) {
      for (final setting in ['volume', 'speed']) {
        test('overlapping $setting commands restore confirmed state '
            '($firstSucceeds, $secondSucceeds)', () async {
          final library = _createLibraryFacade();
          final native = _RecordingNativePlaybackRepository();
          final playback = PlaybackFacade.create(
            databaseRepository:
                library.databaseRepository as PlaybackPersistenceRepository,
            nativeRepository: native,
          )..configurePersistence(enabled: false);
          final session = _session('overlap-$setting')
            ..loadedPath = '/tracks/overlap.mp3';
          playback.registerSession(session);
          addTearDown(() async {
            await playback.dispose();
            await library.dispose();
          });
          final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
          final volume = setting == 'volume';
          if (volume) {
            native.volumeGate = gate;
          } else {
            native.speedGate = gate;
          }
          final first = volume
              ? playback.setSessionVolume(session.id, 0.6, persist: false)
              : playback.setSessionSpeed(session.id, 1.5, persist: false);
          native.volumeGate = null;
          native.speedGate = null;
          native.failVolume = !secondSucceeds;
          native.failSpeed = !secondSucceeds;
          final second = volume
              ? playback.setSessionVolume(session.id, 0.3)
              : playback.setSessionSpeed(session.id, 2);
          expect(volume ? session.volume : session.speed, volume ? 0.3 : 2);
          expect(
            volume ? native.volumeUpdates.length : native.speedUpdates.length,
            1,
          );
          gate.complete(
            firstSucceeds
                ? const NativeSuccess<NativePlaybackSnapshot>()
                : const NativeFailure<NativePlaybackSnapshot>('first failed'),
          );
          await first;
          await second;
          final expected = secondSucceeds
              ? (volume ? 0.3 : 2.0)
              : firstSucceeds
              ? (volume ? 0.6 : 1.5)
              : 1.0;
          expect(volume ? session.volume : session.speed, expected);
          if (!secondSucceeds) {
            expect(
              volume ? session.pendingVolume : session.pendingSpeed,
              isNull,
            );
          }
        });
      }
    }
  }

  for (final volume in [true, false]) {
    test(
      'queued ${volume ? 'volume' : 'speed'} skips a removed session',
      () async {
        final library = _createLibraryFacade();
        final native = _RecordingNativePlaybackRepository();
        final playback = PlaybackFacade.create(
          databaseRepository:
              library.databaseRepository as PlaybackPersistenceRepository,
          nativeRepository: native,
        )..configurePersistence(enabled: false);
        final session = _session('removed-setting')
          ..loadedPath = '/tracks/removed-setting.mp3';
        playback.registerSession(session);
        addTearDown(() async {
          await playback.dispose();
          await library.dispose();
        });
        final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
        if (volume) {
          native.volumeGate = gate;
        } else {
          native.speedGate = gate;
        }
        final first = volume
            ? playback.setSessionVolume(session.id, 0.6)
            : playback.setSessionSpeed(session.id, 1.5);
        final second = volume
            ? playback.setSessionVolume(session.id, 0.3)
            : playback.setSessionSpeed(session.id, 2);
        await playback.removeSession(session.id);
        gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
        await first;
        await second;
        expect(
          volume ? native.volumeUpdates.length : native.speedUpdates.length,
          1,
        );
        expect(playback.sessionById(session.id), isNull);
      },
    );

    test(
      'failed ${volume ? 'volume' : 'speed'} uses the latest native baseline',
      () async {
        final library = _createLibraryFacade();
        final native = _RecordingNativePlaybackRepository()
          ..failVolume = true
          ..failSpeed = true;
        final playback = PlaybackFacade.create(
          databaseRepository:
              library.databaseRepository as PlaybackPersistenceRepository,
          nativeRepository: native,
        )..configurePersistence(enabled: false);
        final session = _session('snapshot-setting')
          ..loadedPath = '/tracks/snapshot-setting.mp3';
        playback.registerSession(session);
        addTearDown(() async {
          await playback.dispose();
          await library.dispose();
        });
        playback.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: session.currentTrackPath,
            playing: false,
            playWhenReady: false,
            processingState: 'ready',
            position: Duration.zero,
            bufferedPosition: Duration.zero,
            volume: 0.8,
            speed: 1.25,
            boostGain: 1,
            channelSwapEnabled: false,
          ),
          hasLibraryTrack: (_) => false,
        );
        if (volume) {
          expect(await playback.setSessionVolume(session.id, 0.3), isFalse);
        } else {
          await playback.setSessionSpeed(session.id, 2);
        }
        expect(volume ? session.volume : session.speed, volume ? 0.8 : 1.25);
      },
    );
  }

  test('batch removal commits only native successes', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository()
      ..failedRemovalSessionIds.add('second');
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final first = _session('first');
    final second = _session('second');
    playback
      ..registerSession(first)
      ..registerSession(second);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    final removed = await playback.removeSessions(<String>[
      first.id,
      second.id,
    ]);

    expect(removed, isFalse);
    expect(playback.sessionById(first.id), isNull);
    expect(first.isDisposed, isTrue);
    expect(playback.sessionById(second.id), same(second));
    expect(second.isDisposed, isFalse);
  });

  test('native clear failure keeps every local session', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository()..failClearAll = true;
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('clear-failure');
    playback.registerSession(session);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    final cleared = await playback.clearAllSessions();

    expect(cleared, isFalse);
    expect(playback.sessionById(session.id), same(session));
    expect(session.isDisposed, isFalse);
  });

  test('session removal wins over an in-flight speed command', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('racing')..loadedPath = '/tracks/racing.mp3';
    var settingsChanges = 0;
    playback.attachSessionRuntime(
      onSessionRegistered: (_) {},
      onSessionsRemoved: (_) {},
      onSessionsReordered: () {},
      onSessionStateChanged: () {},
      onSessionSettingsChanged: () => settingsChanges++,
    );
    playback.registerSession(session);
    final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
    native.speedGate = gate;

    final speedChange = playback.setSessionSpeed(session.id, 1.5);
    await Future<void>.delayed(Duration.zero);
    await playback.removeSession(session.id);
    gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
    await speedChange;

    expect(session.isDisposed, isTrue);
    expect(playback.sessionById(session.id), isNull);
    expect(settingsChanges, 1);

    await playback.dispose();
    await library.dispose();
  });

  test(
    'older failed speed command cannot roll back a newer selection',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      final session = _session('speed-race')
        ..loadedPath = '/tracks/speed-race.mp3';
      playback.registerSession(session);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      final firstResponse = Completer<NativeResult<NativePlaybackSnapshot>>();
      native.speedGate = firstResponse;
      final firstChange = playback.setSessionSpeed(session.id, 1.25);
      native.speedGate = null;
      final secondChange = playback.setSessionSpeed(session.id, 1.5);
      expect(session.speed, 1.5);
      expect(native.speedUpdates, [1.25]);

      firstResponse.complete(
        const NativeFailure<NativePlaybackSnapshot>('older request failed'),
      );
      await firstChange;
      await secondChange;

      expect(native.speedUpdates, <double>[1.25, 1.5]);
      expect(session.speed, 1.5);
    },
  );

  test('a stale native snapshot cannot undo a pending speed change', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('speed-snapshot-race')
      ..loadedPath = '/tracks/speed-snapshot-race.mp3';
    playback.registerSession(session);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    final response = Completer<NativeResult<NativePlaybackSnapshot>>();
    native.speedGate = response;
    final change = playback.setSessionSpeed(session.id, 1.5);
    expect(session.speed, 1.5);

    NativePlaybackSnapshot snapshot(double speed) => NativePlaybackSnapshot(
      sessionId: session.id,
      playing: false,
      playWhenReady: false,
      processingState: 'ready',
      position: Duration.zero,
      bufferedPosition: Duration.zero,
      volume: 1,
      speed: speed,
      boostGain: 1,
      channelSwapEnabled: false,
    );

    playback.applyNativeSnapshot(snapshot(1), hasLibraryTrack: (_) => false);
    expect(session.speed, 1.5);

    response.complete(NativeSuccess<NativePlaybackSnapshot>(snapshot(1.5)));
    await change;
    expect(session.speed, 1.5);

    playback.applyNativeSnapshot(snapshot(1), hasLibraryTrack: (_) => false);
    expect(session.speed, 1.5);
    playback.applyNativeSnapshot(snapshot(1.5), hasLibraryTrack: (_) => false);
    expect(session.pendingSpeed, isNull);
    playback.applyNativeSnapshot(snapshot(2), hasLibraryTrack: (_) => false);
    expect(session.speed, 2);
  });

  test(
    'loading playback intent can be paused from the spinner control',
    () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      )..configurePersistence(enabled: false);
      final session = _session('loading_toggle')
        ..setOptimisticState(
          playing: true,
          processingState: ProcessingState.loading,
        )
        ..beginPreparation(showLoading: true, autoPlay: false);
      var pauseCount = 0;
      var prepareCount = 0;
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachSessionRuntime(
          onSessionRegistered: (_) {},
          onSessionsReordered: () {},
          onSessionStateChanged: () {},
        )
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async {
                prepareCount++;
                return true;
              },
          pauseSession: (_) async => pauseCount++,
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              true,
          resolveAdvance: (_, {required forward}) => null,
          hasAdjacent: (_, {required forward}) => false,
        )
        ..registerSession(session);

      await playback.toggleSessionPlayPause(session.id);

      expect(pauseCount, 1);
      expect(prepareCount, 0);
    },
  );

  test(
    'paused session defers audio preparation until playback starts',
    () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      )..configurePersistence(enabled: false);
      var prepareCount = 0;
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });
      playback.attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              prepareCount++;
              session.loadedPath = nextPath;
              return true;
            },
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (_, {required forward}) => null,
        hasAdjacent: (_, {required forward}) => false,
      );
      final track = MusicTrack(
        path: '/tracks/lazy.mp3',
        displayName: 'Lazy',
        groupKey: '/tracks',
        groupTitle: 'Tracks',
        groupSubtitle: '',
        isSingle: true,
      );

      await playback.spawnSession(track, autoPlay: false);
      await playback.pendingSessionPreparation;

      final session = playback.activeSessions.single;
      expect(prepareCount, 0);
      expect(session.loadedPath, isNull);

      final toggle = playback.toggleSessionPlayPause(session.id);

      expect(session.lastPlayedAt, isNotNull);
      await toggle;

      expect(prepareCount, 1);
      expect(session.loadedPath, track.path);
    },
  );

  test('PlaybackFacade owns transport command decisions', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('transport')
      ..customQueueTracks = <MusicTrack>[
        MusicTrack(
          path: '/tracks/first.mp3',
          displayName: 'First',
          groupKey: '/tracks',
          groupTitle: 'Tracks',
          groupSubtitle: '',
          isSingle: false,
        ),
        MusicTrack(
          path: '/tracks/second.mp3',
          displayName: 'Second',
          groupKey: '/tracks',
          groupTitle: 'Tracks',
          groupSubtitle: '',
          isSingle: false,
        ),
      ];
    final preparations = <(String, bool, bool, int?)>[];
    var pauseCount = 0;
    var startCount = 0;
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              preparations.add((
                nextPath,
                forceStartAtZero,
                showLoading,
                targetQueueIndex,
              ));
              return true;
            },
        pauseSession: (session) async => pauseCount++,
        startSession: (session, {required shouldStartTriggerCountdown}) async {
          startCount++;
          return true;
        },
        resolveAdvance: (session, {required forward}) => PlaybackAdvanceResult(
          path: forward ? '/tracks/second.mp3' : '/tracks/first.mp3',
          queueIndex: forward ? 1 : 0,
        ),
        hasAdjacent: (session, {required forward}) => true,
      )
      ..registerSession(session);

    await playback.toggleSessionPlayPause(session.id);
    session.state = const PlayerState(true, ProcessingState.ready);
    await playback.toggleSessionPlayPause(session.id);
    session.state = const PlayerState(false, ProcessingState.ready);
    await playback.toggleSessionPlayPause(session.id);
    await playback.switchSessionTrack(session.id, '/tracks/direct.mp3');
    await playback.switchSessionQueueTrack(session.id, 1);
    await playback.seekSessionToNext(session.id);
    session.setOptimisticPosition(const Duration(seconds: 5));
    session.loadedPath = session.currentTrackPath;
    await playback.seekSessionToPrev(session.id);

    expect(pauseCount, 1);
    expect(startCount, 1);
    expect(preparations, <(String, bool, bool, int?)>[
      ('/tracks/transport.mp3', false, true, null),
      ('/tracks/direct.mp3', true, false, null),
      ('/tracks/second.mp3', true, false, 1),
      ('/tracks/second.mp3', true, false, 1),
    ]);
    expect(native.seekPositions, <Duration>[Duration.zero]);
    expect(playback.hasSessionAdjacentTrack(session.id, forward: true), isTrue);
  });

  test(
    'seekSession clamps negative positions and positions past duration',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      );
      final session = _session('clamped-seek')
        ..duration = const Duration(seconds: 100);
      playback.registerSession(session);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      await playback.seekSession(session.id, const Duration(seconds: -10));
      expect(session.position, Duration.zero);
      expect(native.seekPositions, isEmpty);

      await playback.seekSession(session.id, const Duration(seconds: 150));
      expect(session.position, const Duration(seconds: 100));
      expect(native.seekPositions, isEmpty);
    },
  );

  test(
    'rapid seekSession calls coalesce pending seeks and update optimistic position immediately',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      );
      final session = _session('rapid-seek')
        ..loadedPath = '/tracks/rapid-seek.mp3'
        ..duration = const Duration(seconds: 100);
      playback.registerSession(session);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      // Block the first native seek so subsequent seeks are coalesced.
      final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
      native.seekGate = gate;

      // First seek dispatches to native and blocks on gate
      final firstSeek = playback.seekSession(
        session.id,
        const Duration(seconds: 10),
      );
      expect(session.position, const Duration(seconds: 10));
      expect(native.seekPositions, <Duration>[const Duration(seconds: 10)]);

      // Second rapid seek updates optimistic position immediately, pending native seek is queued
      final secondSeek = playback.seekSession(
        session.id,
        const Duration(seconds: 20),
      );
      expect(session.position, const Duration(seconds: 20));
      expect(native.seekPositions, <Duration>[const Duration(seconds: 10)]);

      // Third rapid seek updates optimistic position and coalesces into the pending native seek
      final thirdSeek = playback.seekSession(
        session.id,
        const Duration(seconds: 30),
      );
      expect(session.position, const Duration(seconds: 30));
      expect(native.seekPositions, <Duration>[const Duration(seconds: 10)]);

      // Now resolve the first native seek
      native.seekGate = null;
      gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
      await firstSeek;

      // Wait for the coalesced pending seek to complete
      await Future.wait([secondSeek, thirdSeek]);

      // The intermediate seek (20s) was coalesced away, only the latest seek (30s) was dispatched!
      expect(native.seekPositions, <Duration>[
        const Duration(seconds: 10),
        const Duration(seconds: 30),
      ]);
      expect(session.position, const Duration(seconds: 30));
    },
  );

  group('seek failure reconciliation', () {
    late LibraryFacade library;
    late _RecordingTestPersistenceRepository database;
    late _RecordingNativePlaybackRepository native;
    late PlaybackFacade playback;
    late PlaybackSession session;

    setUp(() {
      database = _RecordingTestPersistenceRepository();
      library = LibraryFacade.create(databaseRepository: database);
      native = _RecordingNativePlaybackRepository();
      playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      session = _session('failed-seek')
        ..loadedPath = '/tracks/failed-seek.mp3'
        ..lastKnownPosition = const Duration(seconds: 7)
        ..volume = 0.6
        ..speed = 1.5;
      playback.registerSession(session);
      native.snapshotResponse = NativeSuccess(
        NativePlaybackBundleSnapshot(
          sessions: [_seekSnapshot(session.id, const Duration(seconds: 7))],
        ),
      );
    });
    tearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    for (final throws in [false, true]) {
      test(
        'a ${throws ? 'thrown' : 'returned'} failure corrects only position',
        () async {
          final positions = <Duration>[];
          playback.attachSessionRuntime(
            onSessionRegistered: (_) {},
            onSessionsReordered: () {},
            onSessionStateChanged: () {},
            onSessionPositionChanged: (_, position) => positions.add(position),
          );
          native.failSeek = !throws;
          native.seekError = throws ? StateError('native seek failed') : null;
          await playback.seekSession(session.id, const Duration(seconds: 20));

          expect(native.snapshotCalls, 1);
          expect(session.position, const Duration(seconds: 7));
          expect(session.lastPersistedPositionBucket, 1);
          expect(positions.last, const Duration(seconds: 7));
          expect(session.currentTrackPath, '/tracks/failed-seek.mp3');
          expect(session.volume, 0.6);
          expect(session.speed, 1.5);
          expect(session.playbackError, isNull);
        },
      );
    }

    for (final firstSucceeds in [true, false]) {
      test(
        'coalesced latest failure uses actual position after first ${firstSucceeds ? 'success' : 'failure'}',
        () async {
          final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
          native.seekGate = gate;
          final first = playback.seekSession(
            session.id,
            const Duration(seconds: 10),
          );
          final second = playback.seekSession(
            session.id,
            const Duration(seconds: 20),
          );
          final third = playback.seekSession(
            session.id,
            const Duration(seconds: 30),
          );
          native
            ..seekGate = null
            ..failSeek = true
            ..snapshotResponse = NativeSuccess(
              NativePlaybackBundleSnapshot(
                sessions: [
                  _seekSnapshot(
                    session.id,
                    Duration(seconds: firstSucceeds ? 10 : 7),
                  ),
                ],
              ),
            );
          gate.complete(
            firstSucceeds
                ? NativeSuccess(
                    _seekSnapshot(session.id, const Duration(seconds: 10)),
                  )
                : const NativeFailure('first seek failed'),
          );
          await Future.wait([first, second, third]);

          expect(native.seekPositions, [
            const Duration(seconds: 10),
            const Duration(seconds: 30),
          ]);
          expect(native.snapshotCalls, 1);
          expect(session.position, Duration(seconds: firstSucceeds ? 10 : 7));
        },
      );
    }

    test(
      'the corrected position is persisted instead of the failed target',
      () async {
        playback.configurePersistence(enabled: true);
        await playback.flushSessionStatePersistence(sessionId: session.id);
        native
          ..failSeek = true
          ..snapshotGate = Completer()
          ..snapshotStarted = Completer();
        final failed = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        await native.snapshotStarted!.future;
        await playback.flushSessionStatePersistence(sessionId: session.id);
        expect(database.lastPlaybackState?.positionMs, 20000);
        database.sessionUpserts.clear();
        native.snapshotGate!.complete(native.snapshotResponse!);
        await failed;
        await Future<void>.delayed(const Duration(milliseconds: 900));
        expect(database.sessionStateUpserts, 1);
        expect(database.lastPlaybackState?.positionMs, 7000);
        expect(database.sessionUpserts, isEmpty);
      },
    );

    test(
      'a cold local seek invalidates an older correction without native work',
      () async {
        native
          ..failSeek = true
          ..snapshotGate = Completer()
          ..snapshotStarted = Completer();
        final failed = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        await native.snapshotStarted!.future;
        session.loadedPath = null;
        final latest = playback.seekSession(
          session.id,
          const Duration(seconds: 30),
        );
        native.snapshotGate!.complete(native.snapshotResponse!);
        await Future.wait([failed, latest]);
        expect(session.position, const Duration(seconds: 30));
        expect(native.seekPositions, [const Duration(seconds: 20)]);
      },
    );

    test(
      'successful command payload is not reapplied over stream state',
      () async {
        final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
        native.seekGate = gate;
        final seek = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        gate.complete(
          NativeSuccess(
            _seekSnapshot(session.id, Duration.zero, path: '/tracks/stale.mp3'),
          ),
        );
        await seek;
        expect(session.position, const Duration(seconds: 20));
        expect(session.currentTrackPath, '/tracks/failed-seek.mp3');
        expect(session.volume, 0.6);
        expect(native.snapshotCalls, 0);
      },
    );

    test(
      'a new request discards the previous failure correction in flight',
      () async {
        native
          ..failSeek = true
          ..snapshotGate = Completer()
          ..snapshotStarted = Completer();
        final failed = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        await native.snapshotStarted!.future;
        native.failSeek = false;
        final latest = playback.seekSession(
          session.id,
          const Duration(seconds: 30),
        );
        native.snapshotGate!.complete(native.snapshotResponse!);
        await Future.wait([failed, latest]);
        expect(session.position, const Duration(seconds: 30));
        expect(native.seekPositions, [
          const Duration(seconds: 20),
          const Duration(seconds: 30),
        ]);
      },
    );

    for (final change in [
      'generation',
      'track',
      'queue index',
      'queue definition',
      'replacement',
      'remove',
      'clear',
    ]) {
      test('$change discards a late correction', () async {
        native
          ..failSeek = true
          ..snapshotGate = Completer()
          ..snapshotStarted = Completer();
        final failed = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        await native.snapshotStarted!.future;
        switch (change) {
          case 'generation':
            session.invalidatePreparation();
          case 'track':
            session.currentTrackPath = '/tracks/new.mp3';
          case 'queue index':
            session.currentQueueIndex = 1;
          case 'queue definition':
            session.customQueueTracks = const [];
          case 'replacement':
            playback.registerSession(_session(session.id));
          case 'remove':
            await playback.removeSession(session.id);
          case 'clear':
            await playback.clearAllSessions();
        }
        native.snapshotGate!.complete(native.snapshotResponse!);
        await failed;
        expect(session.position, const Duration(seconds: 20));
        if (change == 'replacement') {
          expect(playback.sessions.values.single.position, Duration.zero);
        }
      });
    }

    for (final missing in ['failure', 'session', 'track', 'queue index']) {
      test(
        'unusable $missing snapshot leaves correction to the stream',
        () async {
          native.failSeek = true;
          native.snapshotResponse = missing == 'failure'
              ? const NativeFailure('snapshot failed')
              : NativeSuccess(
                  NativePlaybackBundleSnapshot(
                    sessions: [
                      _seekSnapshot(
                        missing == 'session' ? 'other' : session.id,
                        const Duration(seconds: 7),
                        path: missing == 'track' ? '/tracks/other.mp3' : null,
                        queueIndex: missing == 'queue index' ? 1 : 0,
                      ),
                    ],
                  ),
                );
          await playback.seekSession(session.id, const Duration(seconds: 20));
          expect(session.position, const Duration(seconds: 20));
          expect(session.playbackError, isNull);
        },
      );
    }

    test(
      'old seek cleanup preserves a replacement run with the same ID',
      () async {
        final oldGate = Completer<NativeResult<NativePlaybackSnapshot>>();
        native.seekGate = oldGate;
        final old = playback.seekSession(
          session.id,
          const Duration(seconds: 10),
        );
        final queuedOld = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        await playback.removeSession(session.id);
        await queuedOld;
        final replacement = _session(session.id)
          ..loadedPath = session.currentTrackPath;
        playback.registerSession(replacement);
        final newGate = Completer<NativeResult<NativePlaybackSnapshot>>();
        native.seekGate = newGate;
        final current = playback.seekSession(
          session.id,
          const Duration(seconds: 30),
        );
        oldGate.complete(const NativeFailure('old seek failed'));
        await old;
        final queued = playback.seekSession(
          session.id,
          const Duration(seconds: 40),
        );
        expect(native.seekPositions, [
          const Duration(seconds: 10),
          const Duration(seconds: 30),
        ]);
        native.seekGate = null;
        newGate.complete(
          NativeSuccess(_seekSnapshot(session.id, const Duration(seconds: 30))),
        );
        await Future.wait([current, queued]);
        expect(native.seekPositions.last, const Duration(seconds: 40));
        expect(replacement.position, const Duration(seconds: 40));
        expect(native.snapshotCalls, 0);
      },
    );
  });

  test('a track switch drops a queued seek for the previous track', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('seek-then-switch')
      ..loadedPath = '/tracks/seek-then-switch.mp3';
    playback
      ..attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              session.beginPreparation(
                showLoading: showLoading,
                autoPlay: autoPlay,
              );
              session.currentTrackPath = nextPath;
              return true;
            },
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (_, {required forward}) => null,
        hasAdjacent: (_, {required forward}) => false,
      )
      ..registerSession(session);
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });

    final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
    native.seekGate = gate;
    final firstSeek = playback.seekSession(
      session.id,
      const Duration(seconds: 10),
    );
    final queuedSeek = playback.seekSession(
      session.id,
      const Duration(seconds: 20),
    );
    await playback.switchSessionTrack(session.id, '/tracks/new.mp3');

    native.seekGate = null;
    gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
    await Future.wait([firstSeek, queuedSeek]);

    expect(session.currentTrackPath, '/tracks/new.mp3');
    expect(native.seekPositions, [const Duration(seconds: 10)]);
  });

  test(
    'a replacement session drops a queued seek from the old session',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      final oldSession = _session('reused-id')
        ..loadedPath = '/tracks/reused-id.mp3';
      playback.registerSession(oldSession);
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });

      final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
      native.seekGate = gate;
      final firstSeek = playback.seekSession(
        oldSession.id,
        const Duration(seconds: 10),
      );
      final queuedSeek = playback.seekSession(
        oldSession.id,
        const Duration(seconds: 20),
      );
      playback.registerSession(_session(oldSession.id));

      native.seekGate = null;
      gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
      await Future.wait([firstSeek, queuedSeek]);

      expect(native.seekPositions, [const Duration(seconds: 10)]);
    },
  );

  for (final action in ['remove', 'clear', 'dispose']) {
    test(
      '$action releases queued seek waiters before an active native seek returns',
      () async {
        final library = _createLibraryFacade();
        final native = _RecordingNativePlaybackRepository();
        final playback = PlaybackFacade.create(
          databaseRepository:
              library.databaseRepository as PlaybackPersistenceRepository,
          nativeRepository: native,
        )..configurePersistence(enabled: false);
        final session = _session('queued-seek-$action')
          ..loadedPath = '/tracks/queued-seek-$action.mp3';
        playback.registerSession(session);
        final gate = Completer<NativeResult<NativePlaybackSnapshot>>();
        native.seekGate = gate;
        var disposed = false;
        addTearDown(() async {
          if (!gate.isCompleted) {
            gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
          }
          if (!disposed) await playback.dispose();
          await library.dispose();
        });
        final active = playback.seekSession(
          session.id,
          const Duration(seconds: 10),
        );
        final queued = playback.seekSession(
          session.id,
          const Duration(seconds: 20),
        );
        switch (action) {
          case 'remove':
            await playback.removeSession(session.id);
          case 'clear':
            await playback.clearAllSessions();
          case 'dispose':
            await playback.dispose();
            disposed = true;
        }
        await queued.timeout(const Duration(seconds: 1));
        expect(native.seekPositions, [const Duration(seconds: 10)]);
        gate.complete(const NativeSuccess<NativePlaybackSnapshot>());
        await active;
      },
    );
  }

  for (final synchronized in [true, false]) {
    test(
      'playback error retries a loaded source (queue synchronized: $synchronized)',
      () async {
        final library = _createLibraryFacade();
        final playback = PlaybackFacade.create(
          databaseRepository:
              library.databaseRepository as PlaybackPersistenceRepository,
        )..configurePersistence(enabled: false);
        final session = _session('failed-native-source')
          ..loadedPath = '/tracks/failed.mp3'
          ..finishPreparation(
            0,
            prepared: false,
            autoPlay: false,
            error: 'network failed',
          )
          ..state = const PlayerState(false, ProcessingState.idle);
        if (synchronized) {
          session.nativePlaybackQueueCache = [
            {'path': session.currentTrackPath},
          ];
        }
        var prepareCount = 0;
        var startCount = 0;
        addTearDown(() async {
          await playback.dispose();
          await library.dispose();
        });
        playback
          ..attachPlaybackCommands(
            prepareSession:
                (
                  session, {
                  required nextPath,
                  autoPlay = true,
                  forceStartAtZero = false,
                  showLoading = true,
                  targetQueueIndex,
                }) async {
                  prepareCount++;
                  return true;
                },
            pauseSession: (_) async {},
            startSession: (_, {required shouldStartTriggerCountdown}) async {
              startCount++;
              return true;
            },
            resolveAdvance: (_, {required forward}) => null,
            hasAdjacent: (_, {required forward}) => false,
          )
          ..registerSession(session);

        await playback.toggleSessionPlayPause(session.id);

        expect(session.lastPlayedAt, isNotNull);
        expect(prepareCount, synchronized ? 0 : 1);
        expect(startCount, synchronized ? 1 : 0);
      },
    );
  }

  test('track changes preserve the session playback intent', () async {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    )..configurePersistence(enabled: false);
    final session = _session('adjacent_playback_intent')
      ..state = const PlayerState(false, ProcessingState.ready)
      ..customQueueTracks = <MusicTrack>[
        MusicTrack(
          path: '/tracks/first.mp3',
          displayName: 'First',
          groupKey: '/tracks',
          groupTitle: 'Tracks',
          groupSubtitle: '',
          isSingle: false,
        ),
        MusicTrack(
          path: '/tracks/second.mp3',
          displayName: 'Second',
          groupKey: '/tracks',
          groupTitle: 'Tracks',
          groupSubtitle: '',
          isSingle: false,
        ),
      ];
    final autoPlayValues = <bool>[];
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              autoPlayValues.add(autoPlay);
              return true;
            },
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (_, {required forward}) => PlaybackAdvanceResult(
          path: forward ? '/tracks/next.mp3' : '/tracks/previous.mp3',
        ),
        hasAdjacent: (_, {required forward}) => true,
      )
      ..registerSession(session);

    await playback.switchSessionTrack(session.id, '/tracks/direct.mp3');
    await playback.switchSessionQueueTrack(session.id, 1);
    await playback.seekSessionToNext(session.id);
    await playback.seekSessionToPrev(session.id);

    session.state = const PlayerState(true, ProcessingState.ready);
    await playback.switchSessionTrack(session.id, '/tracks/direct.mp3');
    await playback.switchSessionQueueTrack(session.id, 1);
    await playback.seekSessionToNext(session.id);
    await playback.seekSessionToPrev(session.id);

    expect(autoPlayValues, <bool>[
      false,
      false,
      false,
      false,
      true,
      true,
      true,
      true,
    ]);
  });

  test('track changes suppress transient playback loading', () async {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    )..configurePersistence(enabled: false);
    final session = _session('adjacent_loading');
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              session.beginPreparation(showLoading: false, autoPlay: true);
              session.setOptimisticState(
                processingState: ProcessingState.buffering,
              );
              return true;
            },
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (_, {required forward}) => PlaybackAdvanceResult(
          path: forward ? '/tracks/next.mp3' : '/tracks/previous.mp3',
        ),
        hasAdjacent: (_, {required forward}) => true,
      )
      ..registerSession(session);

    session.state = const PlayerState(true, ProcessingState.ready);
    await playback.switchSessionTrack(session.id, '/tracks/direct.mp3');

    expect(session.isPlaybackLoading, isFalse);

    session.cancelPlaybackStart(session.loadGeneration);
    session.setOptimisticState(processingState: ProcessingState.ready);
    await playback.switchSessionQueueTrack(session.id, 0);

    expect(session.isPlaybackLoading, isFalse);

    session.cancelPlaybackStart(session.loadGeneration);
    session.setOptimisticState(processingState: ProcessingState.ready);
    await playback.seekSessionToNext(session.id);

    expect(session.isPlaybackLoading, isFalse);

    session.cancelPlaybackStart(session.loadGeneration);
    session.setOptimisticState(processingState: ProcessingState.ready);
    await playback.seekSessionToPrev(session.id);

    expect(session.isPlaybackLoading, isFalse);
  });

  test(
    'toggleSessionPlayPause suppresses transient loading when starting playback',
    () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      )..configurePersistence(enabled: false);
      final session = _session('toggle_loading')
        ..state = const PlayerState(false, ProcessingState.ready);
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async {
                return true;
              },
          pauseSession: (_) async {},
          startSession:
              (session, {required shouldStartTriggerCountdown}) async {
                session.beginTransportCommand(commandId: 1, playing: true);
                return true;
              },
          resolveAdvance: (_, {required forward}) => null,
          hasAdjacent: (_, {required forward}) => false,
        )
        ..registerSession(session);

      await playback.toggleSessionPlayPause(session.id);

      expect(session.effectivePlaying, isTrue);
      expect(session.isPlaybackLoading, isFalse);
    },
  );

  test(
    'rapid adjacent track commands do not duplicate in-flight preparation',
    () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      )..configurePersistence(enabled: false);
      final session = _session('rapid_adjacent');
      final preparationReleases = <Completer<void>>[];
      final preparedPaths = <String>[];
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async {
                final release = Completer<void>();
                preparationReleases.add(release);
                preparedPaths.add(nextPath);
                session.markNativePreparation(session.loadGeneration, nextPath);
                await release.future;
                session.markNativePreparation(session.loadGeneration, null);
                return true;
              },
          pauseSession: (_) async {},
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              true,
          resolveAdvance: (_, {required forward}) => PlaybackAdvanceResult(
            path: forward ? '/tracks/next.mp3' : '/tracks/previous.mp3',
          ),
          hasAdjacent: (_, {required forward}) => true,
        )
        ..registerSession(session);

      final next = playback.seekSessionToNext(session.id);
      await Future<void>.delayed(Duration.zero);
      await playback.seekSessionToNext(session.id);

      expect(preparedPaths, <String>['/tracks/next.mp3']);
      preparationReleases.single.complete();
      await next;

      final previous = playback.seekSessionToPrev(session.id);
      await Future<void>.delayed(Duration.zero);
      await playback.seekSessionToPrev(session.id);

      expect(preparedPaths, <String>[
        '/tracks/next.mp3',
        '/tracks/previous.mp3',
      ]);
      preparationReleases.last.complete();
      await previous;
    },
  );

  test(
    'sequential play pauses instead of auto-advancing on completion',
    () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: NativePlaybackRepository(
          bridge: WindowsPlaybackBridge(),
        ),
      )..configurePersistence(enabled: false);
      final session = _session('sequential_once')
        ..loopMode = SessionLoopMode.folderOnce;
      var completedCount = 0;
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachSessionRuntime(
          onSessionRegistered: (_) {},
          onSessionsReordered: () {},
          onSessionStateChanged: () {},
          onSessionCompleted: (_) => completedCount++,
        )
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async => true,
          pauseSession: (_) async {},
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              true,
          resolveAdvance: (_, {required forward}) =>
              const PlaybackAdvanceResult(path: '/tracks/next.mp3'),
          hasAdjacent: (_, {required forward}) => true,
        )
        ..registerSession(session);

      session.setOptimisticState(
        playing: false,
        processingState: ProcessingState.completed,
      );
      await Future<void>.delayed(Duration.zero);

      expect(completedCount, 0);
      expect(session.isLoading, isFalse);
      expect(session.isAdvancingAfterCompletion, isFalse);
    },
  );

  for (final superseding in [
    'none',
    'preparation',
    'transport',
    'replacement',
  ]) {
    test('completion failure respects $superseding state', () async {
      final library = _createLibraryFacade();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: NativePlaybackRepository(
          bridge: WindowsPlaybackBridge(),
        ),
      )..configurePersistence(enabled: false);
      final session = _session('completion_failure')
        ..loopMode = SessionLoopMode.folderSequential;
      final release = Completer<void>();
      var started = false;
      var currentSession = session;
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachSessionRuntime(
          onSessionRegistered: (_) {},
          onSessionsReordered: () {},
          onSessionStateChanged: () {},
          onSessionCompleted: (_) async {
            started = true;
            await release.future;
            throw StateError('next track failed');
          },
        )
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async => true,
          pauseSession: (_) async {},
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              true,
          resolveAdvance: (_, {required forward}) =>
              const PlaybackAdvanceResult(path: '/tracks/next.mp3'),
          hasAdjacent: (_, {required forward}) => true,
        )
        ..registerSession(session);

      session.setOptimisticState(
        playing: false,
        processingState: ProcessingState.completed,
      );
      await Future<void>.delayed(Duration.zero);
      expect(started, isTrue);
      switch (superseding) {
        case 'preparation':
          session.beginPreparation(showLoading: false, autoPlay: true);
          break;
        case 'transport':
          session.beginTransportCommand(commandId: 1, playing: true);
          break;
        case 'replacement':
          currentSession = _session(session.id)
            ..beginPreparation(showLoading: true, autoPlay: false);
          playback.registerSession(currentSession);
          addTearDown(currentSession.shutdown);
          break;
      }
      release.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      if (superseding == 'none') {
        expect(session.isLoading, isFalse);
        expect(session.isAdvancingAfterCompletion, isFalse);
        expect(session.playbackError, contains('next track failed'));
      } else {
        expect(currentSession.isLoading, isTrue);
        expect(currentSession.playbackError, isNull);
      }
    });
  }

  test('PlaybackFacade owns loop mode state and synchronization', () async {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    )..configurePersistence(enabled: false);
    final session = _session('loop');
    final synchronizedModes = <SessionLoopMode>[];
    var settingsChanges = 0;
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..attachSessionRuntime(
        onSessionRegistered: (_) {},
        onSessionsReordered: () {},
        onSessionStateChanged: () {},
        onSessionSettingsChanged: () => settingsChanges++,
      )
      ..attachLoopModeSynchronizer((session, mode) async {
        synchronizedModes.add(mode);
      })
      ..registerSession(session);

    await playback.setSessionLoopMode(
      session.id,
      SessionLoopMode.crossSequential,
    );
    await playback.setSessionLoopMode(session.id, SessionLoopMode.folderRandom);
    await playback.setSessionLoopMode(session.id, SessionLoopMode.single);
    await Future<void>.delayed(Duration.zero);

    expect(session.loopMode, SessionLoopMode.single);
    expect(session.nonSingleLoopMode, SessionLoopMode.folderRandom);
    expect(settingsChanges, 3);
    expect(synchronizedModes, <SessionLoopMode>[
      SessionLoopMode.crossSequential,
      SessionLoopMode.folderRandom,
      SessionLoopMode.single,
    ]);
  });

  test('PlaybackFacade owns audio effect updates and rollback', () async {
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final session = _session('effects')..loadedPath = '/tracks/effects.mp3';
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..attachSessionRuntime(
        onSessionRegistered: (_) {},
        onSessionsReordered: () {},
        onSessionStateChanged: () {},
      )
      ..registerSession(session);

    await playback.setSessionSkipSilence(session.id, true);
    expect(session.audioEffects.skipSilenceEnabled, isTrue);
    expect(native.audioEffectsCalls, 1);

    native.failAudioEffects = true;
    await playback.setSessionSoundField(session.id, panning: 0.5, frontBack: 0);

    expect(session.audioEffects.panning, 0.0);
    expect(native.audioEffectsCalls, 2);
  });

  test('PlaybackFacade owns track and playback queue session creation', () {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    addTearDown(() async {
      for (final session in playback.sessions.values) {
        await session.shutdown();
      }
      await playback.dispose();
      await library.dispose();
    });
    final registered = <String>[];
    playback.attachSessionRuntime(
      onSessionRegistered: (session) => registered.add(session.id),
      onSessionsReordered: () {},
      onSessionStateChanged: () {},
    );
    final track = MusicTrack(
      path: '/tracks/created.mp3',
      displayName: 'Created',
      groupKey: '/tracks',
      groupTitle: 'Tracks',
      groupSubtitle: '',
      isSingle: true,
    );

    final trackSession = playback.createTrackSession(
      track,
      loopMode: SessionLoopMode.single,
      volume: 4,
      customQueueTracks: <MusicTrack>[track],
    );
    final queueSession = playback.createPlaybackQueue('Queue 1');

    expect(trackSession.currentTrackPath, track.path);
    expect(trackSession.loopMode, SessionLoopMode.single);
    expect(trackSession.nonSingleLoopMode, SessionLoopMode.folderSequential);
    expect(PlaybackFacade.maxSessionVolume, 3);
    expect(trackSession.volume, 3);
    expect(trackSession.state.processingState, ProcessingState.idle);
    expect(trackSession.customQueueTracks, <MusicTrack>[track]);
    expect(queueSession.currentTrackPath, isEmpty);
    expect(queueSession.playbackQueue?.name, 'Queue 1');
    expect(queueSession.loopMode, SessionLoopMode.crossSequential);
    expect(queueSession.nonSingleLoopMode, SessionLoopMode.crossSequential);
    expect(queueSession.customQueueTracks, isEmpty);
    expect(registered, <String>[trackSession.id, queueSession.id]);
    expect(trackSession.id, isNot(queueSession.id));
  });

  test('PlaybackFacade can disable session persistence scheduling', () async {
    final database = _RecordingTestPersistenceRepository();
    final library = LibraryFacade.create(databaseRepository: database);
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    addTearDown(() async {
      await playback.dispose();
      await library.dispose();
    });
    playback.configurePersistence(enabled: false);
    final queue = playback.createPlaybackQueue('No persistence');
    addTearDown(queue.shutdown);

    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(database.orderSaves, 0);
    expect(playback.hasScheduledSessionStatePersistence, isFalse);
    expect(playback.hasScheduledSessionOrderPersistence, isFalse);
  });

  test('PlaybackFacade normalizes native snapshots after a path retarget', () {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    final session = _session('retargeted')
      ..currentTrackPath = '/new/work/track.mp3';
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..registerSession(session)
      ..rememberRetargetedPath('/old/work', '/new/work');

    final application = playback.applyNativeSnapshot(
      NativePlaybackSnapshot(
        sessionId: 'retargeted',
        path: '/old/work/track.mp3',
        playing: true,
        playWhenReady: true,
        processingState: 'ready',
        position: const Duration(seconds: 2),
        bufferedPosition: const Duration(seconds: 4),
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
        transportCommandId: 9,
      ),
      hasLibraryTrack: (_) => false,
    );

    expect(application.applied, isTrue);
    expect(
      PathMatcher.equalsNormalized(
        application.snapshot.path!,
        '/new/work/track.mp3',
      ),
      isTrue,
    );
    expect(
      PathMatcher.equalsNormalized(
        session.currentTrackPath,
        '/new/work/track.mp3',
      ),
      isTrue,
    );
    expect(session.state.playing, isTrue);
    expect(playback.nextTransportCommandId(), 10);
  });

  test(
    'PlaybackFacade reloads native source after a loaded path retarget',
    () async {
      final database = _RecordingTestPersistenceRepository();
      final library = LibraryFacade.create(databaseRepository: database);
      final playback = PlaybackFacade.create(databaseRepository: database);
      playback.configurePersistence(enabled: false);
      final session = _session('retargeted-loaded')
        ..currentTrackPath = '/old/work/track.mp3'
        ..loadedPath = '/old/work/track.mp3'
        ..lastKnownPosition = const Duration(seconds: 12)
        ..setOptimisticState(playing: true);
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });

      String? preparedPath;
      bool? preparedAutoPlay;
      playback
        ..registerSession(session)
        ..attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async {
                preparedPath = nextPath;
                preparedAutoPlay = autoPlay;
                session.loadedPath = nextPath;
                return true;
              },
          pauseSession: (_) async {},
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              true,
          resolveAdvance: (_, {required forward}) => null,
          hasAdjacent: (_, {required forward}) => false,
        );

      await playback.retargetPath('/old/work', '/new/work');

      expect(
        PathMatcher.equalsNormalized(preparedPath!, '/new/work/track.mp3'),
        isTrue,
      );
      expect(preparedAutoPlay, isTrue);
      expect(
        PathMatcher.equalsNormalized(
          session.currentTrackPath,
          '/new/work/track.mp3',
        ),
        isTrue,
      );
      expect(
        PathMatcher.equalsNormalized(
          session.loadedPath!,
          '/new/work/track.mp3',
        ),
        isTrue,
      );
    },
  );

  for (final root in <String>['/library/旧作品', r'C:\音频库\旧作品']) {
    test('retarget updates inactive queue snapshots under $root', () async {
      final playback = PlaybackFacade.create(
        databaseRepository: _RecordingTestPersistenceRepository(),
      )..configurePersistence(enabled: false);
      final track = MusicTrack(
        path: PathMatcher.join(root, 'track.mp3'),
        displayName: 'track.mp3',
        groupKey: root,
        groupTitle: '旧作品',
        groupSubtitle: root,
        isSingle: false,
        manualCoverPath: PathMatcher.join(root, 'cover.jpg'),
        duration: const Duration(minutes: 3),
        tags: const ['标签'],
      );
      final session = _session('queue-retarget')
        ..currentTrackPath = '/unrelated/playing.mp3'
        ..currentQueueIndex = 1
        ..lastKnownPosition = const Duration(seconds: 17)
        ..customQueueTracks = [track]
        ..playbackQueue = PlaybackQueueDefinition(
          name: '我的队列',
          entries: [
            PlaybackQueueEntry(
              id: 'work',
              kind: PlaybackQueueEntryKind.work,
              title: '旧作品',
              tracks: [track],
              workRootPath: root,
            ),
            PlaybackQueueEntry(
              id: 'track',
              kind: PlaybackQueueEntryKind.track,
              title: track.displayName,
              tracks: [track],
            ),
          ],
        );
      playback.registerSession(session);
      addTearDown(playback.dispose);
      final nextRoot = root.replaceFirst('旧作品', '新作品');

      await playback.retargetPath(root, nextRoot);

      final queue = session.playbackQueue!;
      expect(queue.name, '我的队列');
      expect(queue.entries.map((entry) => entry.id), ['work', 'track']);
      expect(queue.entries.first.title, '新作品');
      expect(queue.entries.first.workRootPath, nextRoot);
      expect(
        session.customQueueTracks!.first.path,
        PathMatcher.join(nextRoot, 'track.mp3'),
      );
      expect(
        queue.expandedTracks.every((item) => item.groupTitle == '新作品'),
        isTrue,
      );
      expect(
        queue.expandedTracks.first.manualCoverPath,
        PathMatcher.join(nextRoot, 'cover.jpg'),
      );
      expect(queue.expandedTracks.first.tags, ['标签']);
      expect(session.currentTrackPath, '/unrelated/playing.mp3');
      expect(session.currentQueueIndex, 1);
      expect(session.lastKnownPosition, const Duration(seconds: 17));

      final renamed = PathMatcher.join(nextRoot, 'renamed.mp3');
      await playback.retargetPath(
        PathMatcher.join(nextRoot, 'track.mp3'),
        renamed,
      );
      expect(session.playbackQueue!.entries.last.title, 'renamed.mp3');
      expect(session.playbackQueue!.entries.first.title, '新作品');
      expect(
        session.playbackQueue!.expandedTracks.every(
          (item) => item.path == renamed,
        ),
        isTrue,
      );
    });
  }

  test(
    'PlaybackFacade owns debounced session persistence scheduling',
    () async {
      final database = _RecordingTestPersistenceRepository();
      final library = LibraryFacade.create(databaseRepository: database);
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      );
      addTearDown(() async {
        await playback.dispose();
        await library.dispose();
      });
      final first = _session('persist-first');
      final second = _session('persist-second');
      playback
        ..registerSession(first)
        ..registerSession(second);
      await playback.flushSessionStatePersistence();
      database.sessionUpserts.clear();
      database.sessionUpsertOptions.clear();
      first.volume = 0.7;
      playback
        ..scheduleSessionStatePersistence(
          sessionId: first.id,
          delay: const Duration(milliseconds: 5),
        )
        ..scheduleSessionStatePersistence(
          sessionId: first.id,
          delay: const Duration(milliseconds: 5),
        )
        ..scheduleSessionOrderPersistence(
          delay: const Duration(milliseconds: 5),
        );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(database.sessionUpserts, [first.id]);
      expect(database.sessionUpsertOptions, [
        (includeQueue: false, includeEffects: false),
      ]);
      expect(database.orderSaves, 1);

      first.customQueueTracks = <MusicTrack>[
        MusicTrack(
          path: first.currentTrackPath,
          displayName: 'First',
          groupKey: '/tracks',
          groupTitle: 'Tracks',
          groupSubtitle: '',
          isSingle: true,
        ),
      ];
      playback.scheduleSessionStatePersistence(
        sessionId: first.id,
        delay: const Duration(minutes: 1),
      );
      await playback.flushSessionStatePersistence(sessionId: first.id);
      expect(database.sessionUpserts, [first.id, first.id]);
      expect(database.sessionUpsertOptions.last, (
        includeQueue: true,
        includeEffects: false,
      ));
      await playback.flushSessionStatePersistence(sessionId: first.id);
      expect(database.sessionUpserts, [first.id, first.id]);
    },
  );

  test(
    'position buckets upsert playback state without rewriting all sessions',
    () async {
      final database = _RecordingTestPersistenceRepository();
      final library = LibraryFacade.create(databaseRepository: database);
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
      );
      final session = _session('incremental-position');
      final track = MusicTrack(
        path: '/tracks/incremental-position.mp3',
        displayName: 'Incremental',
        groupKey: '/tracks',
        groupTitle: 'Tracks',
        groupSubtitle: '',
        isSingle: true,
      );
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..registerSession(session)
        ..attachPersistenceRuntime(
          trackByPath: (_) => track,
          recordPlaybackProgress: () => true,
          restoreRuntime: (_, {required focusedSessionId}) async {},
          updatePlaybackHistory:
              ({
                required trackPath,
                required position,
                required now,
                required updatePlayedAt,
              }) => track.copyWith(
                lastPlayedPosition: position,
                lastPlayedAt: updatePlayedAt ? now : null,
              ),
          onFocusChanged: (_) {},
        );
      await playback.flushSessionStatePersistence(sessionId: session.id);
      playback.observeSession(session);
      database.sessionUpserts.clear();
      database.sessionUpsertOptions.clear();

      session.setOptimisticPosition(const Duration(seconds: 6));
      await Future<void>.delayed(const Duration(milliseconds: 900));

      expect(database.sessionStateUpserts, 1);
      expect(database.sessionUpserts, isEmpty);
      expect(database.lastPlaybackState?.id, session.id);
      expect(database.lastPlaybackState?.positionMs, 6000);
      expect(database.trackUpserts, 1);
      expect(
        database.lastTrack?.lastPlayedPosition,
        const Duration(seconds: 6),
      );
    },
  );

  test('a definition upsert supersedes a pending position upsert', () async {
    final database = _RecordingTestPersistenceRepository();
    final library = LibraryFacade.create(databaseRepository: database);
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    final session = _session('full-supersedes-position');
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback
      ..registerSession(session)
      ..observeSession(session);

    session.setOptimisticPosition(const Duration(seconds: 6));
    playback.scheduleSessionStatePersistence(
      delay: const Duration(milliseconds: 5),
    );
    await Future<void>.delayed(const Duration(milliseconds: 850));
    expect(database.sessionUpserts, [session.id]);
    expect(database.sessionUpsertOptions, [
      (includeQueue: true, includeEffects: true),
    ]);
    expect(database.sessionStateUpserts, 0);
  });

  test('PlaybackFacade owns queue metadata and track snapshots', () async {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    final original = MusicTrack(
      path: '/tracks/a.mp3',
      displayName: 'Old',
      groupKey: '/tracks',
      groupTitle: 'Tracks',
      groupSubtitle: '',
      isSingle: true,
    );
    final updated = MusicTrack(
      path: '/tracks/a.mp3',
      displayName: 'Updated',
      groupKey: '/tracks',
      groupTitle: 'Tracks',
      groupSubtitle: '',
      isSingle: true,
    );
    final queueSession = _session('queue')
      ..customQueueTracks = <MusicTrack>[original]
      ..playbackQueue = PlaybackQueueDefinition(
        name: 'Before',
        entries: <PlaybackQueueEntry>[
          PlaybackQueueEntry(
            id: 'entry',
            kind: PlaybackQueueEntryKind.track,
            title: 'Track',
            tracks: <MusicTrack>[original],
          ),
        ],
      );
    addTearDown(() async {
      await queueSession.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    var changeCount = 0;
    var synchronizeCount = 0;
    playback.attachSessionRuntime(
      onSessionRegistered: (_) {},
      onSessionsReordered: () {},
      onSessionStateChanged: () => changeCount++,
    );
    playback.attachPlaybackQueueSynchronizer((
      session, {
      selectFirst = false,
    }) async {
      synchronizeCount++;
      session.customQueueTracks = session.playbackQueue?.expandedTracks;
    });
    playback.registerSession(queueSession);

    expect(playback.renamePlaybackQueue('queue', 'After'), isTrue);
    expect(playback.setPlaybackQueueColorValue('queue', 0xff112233), isTrue);
    expect(playback.replaceSessionTrackSnapshots(updated), isTrue);
    await playback.addTrackToPlaybackQueue('queue', updated);
    final addedEntry = queueSession.playbackQueue!.entries.last;
    await playback.removePlaybackQueueEntry('queue', addedEntry.id);

    expect(queueSession.playbackQueue?.name, 'After');
    expect(queueSession.playbackQueue?.colorValue, 0xff112233);
    expect(queueSession.customQueueTracks?.single.displayName, 'Updated');
    expect(
      queueSession.playbackQueue?.entries.single.tracks.single.displayName,
      'Updated',
    );
    // Metadata-only queue edits publish session snapshots without firing
    // full runtime change notifications; adding publishes before and after sync.
    expect(changeCount, 4);
    expect(synchronizeCount, 2);
    expect(addedEntry.id, startsWith('queue_entry_'));
    expect(queueSession.playbackQueue?.entries, hasLength(1));
  });

  test(
    'queue reorder publishes immediately and persists order with playback index',
    () async {
      final database = _RecordingTestPersistenceRepository();
      final library = LibraryFacade.create(databaseRepository: database);
      final playback = PlaybackFacade.create(databaseRepository: database);
      final first = MusicTrack(
        path: '/tracks/first.mp3',
        displayName: 'First',
        groupKey: '/tracks',
        groupTitle: 'Tracks',
        groupSubtitle: '',
        isSingle: true,
      );
      final second = MusicTrack(
        path: '/tracks/second.mp3',
        displayName: 'Second',
        groupKey: '/tracks',
        groupTitle: 'Tracks',
        groupSubtitle: '',
        isSingle: true,
      );
      final session = _session('queue-reorder')
        ..currentTrackPath = first.path
        ..currentQueueIndex = 0
        ..playbackQueue = PlaybackQueueDefinition(
          name: 'Queue',
          entries: <PlaybackQueueEntry>[
            PlaybackQueueEntry(
              id: 'first',
              kind: PlaybackQueueEntryKind.track,
              title: first.displayName,
              tracks: <MusicTrack>[first],
            ),
            PlaybackQueueEntry(
              id: 'second',
              kind: PlaybackQueueEntryKind.track,
              title: second.displayName,
              tracks: <MusicTrack>[second],
            ),
            PlaybackQueueEntry(
              id: 'third',
              kind: PlaybackQueueEntryKind.track,
              title: first.displayName,
              tracks: <MusicTrack>[first],
            ),
          ],
        );
      final synchronizationStarted = Completer<void>();
      final synchronizationFinished = Completer<void>();
      var stateChanges = 0;
      addTearDown(() async {
        await session.shutdown();
        await playback.dispose();
        await library.dispose();
      });
      playback
        ..attachSessionRuntime(
          onSessionRegistered: (_) {},
          onSessionsReordered: () {},
          onSessionStateChanged: () => stateChanges++,
        )
        ..attachPlaybackQueueSynchronizer((_, {selectFirst = false}) async {
          if (!synchronizationStarted.isCompleted) {
            synchronizationStarted.complete();
          }
          await synchronizationFinished.future;
        })
        ..registerSession(session);
      await playback.flushSessionStatePersistence(sessionId: session.id);

      final reorder = playback.reorderPlaybackQueueEntry(session.id, 0, 2);
      await synchronizationStarted.future;

      expect(session.playbackQueue?.entries.map((entry) => entry.id), <String>[
        'second',
        'first',
        'third',
      ]);
      expect(stateChanges, 1);

      synchronizationFinished.complete();
      await reorder;
      await playback.flushSessionStatePersistence(sessionId: session.id);
      expect(database.lastQueueEntryPositions, {'second': 0, 'first': 1});
      expect(database.sessionUpsertOptions.last.includeQueue, isFalse);
      expect(database.lastPlaybackState?.currentQueueIndex, 1);

      await playback.addTrackToPlaybackQueue(session.id, first);
      await playback.flushSessionStatePersistence(sessionId: session.id);
      expect(database.lastQueueEntryPositions, isNull);
      expect(database.sessionUpsertOptions.last.includeQueue, isTrue);
    },
  );

  test('queue child removal keeps the current track and other entries', () async {
    final database = _RecordingTestPersistenceRepository();
    final playback = PlaybackFacade.create(databaseRepository: database);
    final session = _session('queue-child-removal');
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
    });
    final first = MusicTrack(
      path: '/tracks/first.mp3',
      displayName: 'First',
      groupKey: '/tracks',
      groupTitle: 'Tracks',
      groupSubtitle: '',
      isSingle: false,
    );
    final second = MusicTrack(
      path: '/tracks/second.mp3',
      displayName: 'Second',
      groupKey: '/tracks',
      groupTitle: 'Tracks',
      groupSubtitle: '',
      isSingle: false,
    );
    session
      ..currentTrackPath = second.path
      ..currentQueueIndex = 1
      ..playbackQueue = PlaybackQueueDefinition(
        name: 'Queue',
        entries: [
          PlaybackQueueEntry(
            id: 'work',
            kind: PlaybackQueueEntryKind.work,
            title: 'Tracks',
            tracks: [first, second],
          ),
          PlaybackQueueEntry(
            id: 'standalone',
            kind: PlaybackQueueEntryKind.track,
            title: first.displayName,
            tracks: [first],
          ),
        ],
      );
    playback.registerSession(session);
    expect(
      playback.replaceSessionTrackSnapshots(first.copyWith(isFavorite: true)),
      isTrue,
    );
    await playback.removePlaybackQueueEntry(session.id, 'work', tracks: [first]);
    await playback.flushSessionStatePersistence(sessionId: session.id);

    final queue = session.playbackQueue!;
    expect(queue.entries.map((entry) => entry.id), ['work', 'standalone']);
    expect(queue.entries.first.tracks.single.path, second.path);
    expect(queue.entries.last.tracks.single.path, first.path);
    expect(session.currentQueueIndex, 0);
    expect(session.currentTrackPath, second.path);
    expect(database.lastPlaybackState?.currentQueueIndex, 0);
    expect(database.sessionUpsertOptions.last.includeQueue, isTrue);
  });

  _backgroundBucketTests();
}

final class _RecordingTestPersistenceRepository
    extends TestPersistenceRepository {
  final sessionUpserts = <String>[];
  final deletedSessionIds = <String>[];
  final sessionUpsertOptions = <({bool includeQueue, bool includeEffects})>[];
  Map<String, int>? lastQueueEntryPositions;
  int sessionStateUpserts = 0;
  int trackUpserts = 0;
  int orderSaves = 0;
  PersistedPlaybackSession? lastPlaybackState;
  MusicTrack? lastTrack;

  @override
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  }) async {
    sessionUpserts.add(session.id);
    sessionUpsertOptions.add((
      includeQueue: includeQueue,
      includeEffects: includeEffects,
    ));
    lastPlaybackState = session;
    lastQueueEntryPositions = queueEntryPositions;
  }

  @override
  Future<void> deleteSessions(List<String> sessionIds) async {
    deletedSessionIds.addAll(sessionIds);
  }

  @override
  Future<void> upsertSessionPlaybackStates(
    List<PersistedPlaybackSession> sessions,
  ) async {
    sessionStateUpserts += sessions.length;
    lastPlaybackState = sessions.last;
  }

  @override
  Future<void> updateTrackPlaybackHistory(List<MusicTrack> tracks) async {
    trackUpserts++;
    lastTrack = tracks.single;
  }

  @override
  Future<void> updateSessionOrder(List<String> sessionIds) async {
    orderSaves++;
  }

}

LibraryFacade _createLibraryFacade() {
  return LibraryFacade.create(databaseRepository: TestPersistenceRepository());
}

void _backgroundBucketTests() {
  test('background mode coarsens the position persistence bucket', () {
    final library = _createLibraryFacade();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
    );
    final session = _session('bucket');
    addTearDown(() async {
      await session.shutdown();
      await playback.dispose();
      await library.dispose();
    });
    playback.registerSession(session);

    expect(
      playback.positionBucketSeconds,
      PlaybackFacade.foregroundPositionBucketSeconds,
    );

    session.lastKnownPosition = const Duration(seconds: 97);
    playback.setBackgroundMode(true);

    expect(
      playback.positionBucketSeconds,
      PlaybackFacade.backgroundPositionBucketSeconds,
    );
    // Buckets are re-based so the first background tick is not a spurious write.
    expect(
      session.lastPersistedPositionBucket,
      97 ~/ PlaybackFacade.backgroundPositionBucketSeconds,
    );

    playback.setBackgroundMode(false);

    expect(
      playback.positionBucketSeconds,
      PlaybackFacade.foregroundPositionBucketSeconds,
    );
    expect(
      session.lastPersistedPositionBucket,
      97 ~/ PlaybackFacade.foregroundPositionBucketSeconds,
    );
  });

  test(
    'PlaybackSession.trackForPath matches Windows paths case-insensitively across slashes',
    () {
      final first = MusicTrack(
        path: r'C:\Audio\WorkA\Track01.mp3',
        displayName: 'Track01',
        groupKey: r'C:\Audio\WorkA',
        groupTitle: 'WorkA',
        groupSubtitle: '',
        isSingle: false,
      );
      final second = MusicTrack(
        path: r'D:\Library\SubDir\Track02.FLAC',
        displayName: 'Track02',
        groupKey: r'D:\Library\SubDir',
        groupTitle: 'SubDir',
        groupSubtitle: '',
        isSingle: false,
      );
      final session = PlaybackSession(
        id: 'win-case',
        currentTrackPath: first.path,
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.folderSequential,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.idle),
        customQueueTracks: <MusicTrack>[first, second],
      );

      expect(session.trackForPath('c:/audio/worka/track01.mp3'), same(first));
      expect(
        session.trackForPath(r'D:\LIBRARY\SUBDIR\track02.flac'),
        same(second),
      );
      expect(
        session.trackForPath('d:/library/subdir/Track02.flac'),
        same(second),
      );
    },
  );

  test(
    'PlaybackFacade.dispose disposes nativeRepository before closing revision stream and ignores late updates',
    () async {
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      addTearDown(library.dispose);

      var revisionStreamClosed = false;
      final sub = playback.persistedUriReferenceRevisions.listen(
        (_) {},
        onDone: () => revisionStreamClosed = true,
      );
      addTearDown(sub.cancel);

      var sawOpenDuringNativeDispose = false;
      native.onDispose = () {
        sawOpenDuringNativeDispose = !revisionStreamClosed;
        // Late retained URI emission during/after disposal must not throw.
        playback.updateNativeSessionRetainedContentUris('s1', const [
          'content://provider/doc/1',
        ]);
      };

      await playback.dispose();

      expect(native.disposeCount, 1);
      expect(sawOpenDuringNativeDispose, isTrue);
      expect(revisionStreamClosed, isTrue);
      expect(
        () => playback.updateNativeSessionRetainedContentUris('s1', const [
          'content://provider/doc/2',
        ]),
        returnsNormally,
      );
    },
  );

  test(
    'seeking a completed session clears completed state so play preserves seek position',
    () async {
      final playback = PlaybackFacade.create(
        databaseRepository: TestPersistenceRepository(),
      )..configurePersistence(enabled: false);
      addTearDown(playback.dispose);
      bool? preparedForceStartAtZero;
      playback.attachPlaybackCommands(
        prepareSession:
            (
              session, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async {
              preparedForceStartAtZero = forceStartAtZero;
              return true;
            },
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (_, {required forward}) => null,
        hasAdjacent: (_, {required forward}) => false,
      );
      final session = _session('completed')
        ..duration = const Duration(minutes: 2)
        ..setOptimisticState(
          playing: false,
          processingState: ProcessingState.completed,
        );
      playback.registerSession(session);

      await playback.seekSession(session.id, const Duration(seconds: 45));
      expect(session.state.processingState, ProcessingState.idle);
      expect(session.position, const Duration(seconds: 45));

      await playback.toggleSessionPlayPause(session.id);
      expect(preparedForceStartAtZero, isFalse);
      expect(session.position, const Duration(seconds: 45));
    },
  );
}

PlaybackSession _session(String id) {
  return PlaybackSession(
    id: id,
    currentTrackPath: '/tracks/$id.mp3',
    loopMode: SessionLoopMode.single,
    nonSingleLoopMode: SessionLoopMode.folderSequential,
    volume: 1,
    createdAt: DateTime(2026),
    state: const PlayerState(false, ProcessingState.idle),
  );
}

final class _RecordingNativePlaybackRepository
    extends NativePlaybackRepository {
  int pauseAllCount = 0;
  int clearAllCount = 0;
  final List<String> removedSessionIds = <String>[];
  final List<Duration> seekPositions = <Duration>[];
  final List<double> volumeUpdates = <double>[];
  final List<double> speedUpdates = <double>[];
  bool failSpeed = false;
  bool failVolume = false;
  bool failPauseAll = false;
  bool failClearAll = false;
  final Set<String> failedRemovalSessionIds = <String>{};
  Completer<NativeResult<NativePlaybackSnapshot>>? speedGate;
  Completer<NativeResult<NativePlaybackSnapshot>>? volumeGate;
  Completer<NativeResult<NativePlaybackSnapshot>>? seekGate;
  bool failSeek = false;
  Object? seekError;
  int snapshotCalls = 0;
  NativeResult<NativePlaybackBundleSnapshot>? snapshotResponse;
  Completer<NativeResult<NativePlaybackBundleSnapshot>>? snapshotGate;
  Completer<void>? snapshotStarted;
  int audioEffectsCalls = 0;
  bool failAudioEffects = false;
  int disposeCount = 0;
  void Function()? onDispose;

  @override
  Future<NativeResult<void>> pauseAll() async {
    pauseAllCount++;
    if (failPauseAll) return const NativeFailure<void>('pause all failed');
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> clearAll() async {
    clearAllCount++;
    if (failClearAll) return const NativeFailure<void>('clear all failed');
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> removeSession(String sessionId) async {
    removedSessionIds.add(sessionId);
    if (failedRemovalSessionIds.contains(sessionId)) {
      return const NativeFailure<void>('remove failed');
    }
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  ) async {
    seekPositions.add(position);
    final gate = seekGate;
    if (gate != null) return gate.future;
    if (seekError != null) throw seekError!;
    if (failSeek) {
      return const NativeFailure(
        'seek failed',
        code: NativeErrorCode.playerError,
      );
    }
    return NativeSuccess(_seekSnapshot(sessionId, position));
  }

  @override
  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() async {
    snapshotCalls++;
    if (snapshotStarted?.isCompleted == false) snapshotStarted!.complete();
    return snapshotGate?.future ??
        snapshotResponse ??
        NativeSuccess(NativePlaybackBundleSnapshot(sessions: []));
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  ) async {
    volumeUpdates.add(volume);
    final gate = volumeGate;
    if (gate != null) return gate.future;
    if (failVolume) {
      return const NativeFailure<NativePlaybackSnapshot>('volume failed');
    }
    return const NativeSuccess<NativePlaybackSnapshot>();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setSpeed(
    String sessionId,
    double speed,
  ) async {
    speedUpdates.add(speed);
    final gate = speedGate;
    if (gate != null) return gate.future;
    if (failSpeed) {
      return const NativeFailure<NativePlaybackSnapshot>('speed failed');
    }
    return const NativeSuccess<NativePlaybackSnapshot>();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setAudioEffects(
    String sessionId,
    NativeAudioEffects effects,
  ) async {
    audioEffectsCalls++;
    if (failAudioEffects) {
      return const NativeFailure<NativePlaybackSnapshot>('effects failed');
    }
    return const NativeSuccess<NativePlaybackSnapshot>();
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    onDispose?.call();
  }
}

NativePlaybackSnapshot _seekSnapshot(
  String sessionId,
  Duration position, {
  String? path,
  int queueIndex = 0,
}) => NativePlaybackSnapshot(
  sessionId: sessionId,
  path: path ?? '/tracks/$sessionId.mp3',
  playing: true,
  playWhenReady: true,
  processingState: 'ready',
  position: position,
  bufferedPosition: position,
  volume: 1,
  boostGain: 1,
  channelSwapEnabled: false,
  queueIndex: queueIndex,
);
