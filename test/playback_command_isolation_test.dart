import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/playback_media_reference.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/network/remote_source_headers.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_cache_service.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart'
    show TimerService;
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/notification_facade.dart';
import 'package:doujin_audio/features/player/application/playback_command_coordinator.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/playback_track_resolver.dart'
    as ports;
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_library_catalog.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Native native;
  late _Catalog catalog;
  late PlaybackFacade playback;
  late PlaybackCommandCoordinator commands;
  late TimerFacade timer;
  late TimerService timerService;
  late NotificationFacade notifications;
  late PlaybackSubtitleService subtitles;
  SubtitleTrack? subtitleTrack;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    native = _Native();
    catalog = _Catalog();
    playback = PlaybackFacade.create(
      databaseRepository: _Persistence(),
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    timerService = TimerService();
    timer = TimerFacade.create(service: timerService);
    notifications = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    subtitleTrack = null;
    subtitles = PlaybackSubtitleService(
      trackResolver: catalog.trackByPath,
      subtitleLoader: (_, _) async => subtitleTrack,
    );
    commands = PlaybackCommandCoordinator(
      library: catalog,
      playback: playback,
      timer: timer,
      notifications: notifications,
      asmrPlaybackCacheEnabled: () => false,
      audioPaths: _Paths(),
      subtitles: subtitles,
      activateAudioSession: () async => true,
      asmrPlaybackCacheService: AsmrPlaybackCacheService(),
      notifyPlaybackChanged: () {},
      syncNotificationState: ({bool immediateUnifiedSync = false}) {},
    );
    playback.attachCommandPort(commands);
    playback.attachPlaybackQueueSynchronizer(commands.syncPlaybackQueueSession);
  });

  tearDown(() async {
    await commands.dispose();
    await native.targets.close();
    await playback.dispose();
    await timer.dispose();
    await notifications.dispose();
    subtitles.dispose();
  });

  test(
    'track-stop completion cannot advance the shared logical queue',
    () async {
      final session = PlaybackSession(
        id: 'stopped',
        currentTrackPath: catalog.tracks.first.path,
        loopMode: SessionLoopMode.crossSequential,
        nonSingleLoopMode: SessionLoopMode.crossSequential,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(true, ProcessingState.ready),
        customQueueTracks: catalog.tracks,
      );
      playback.registerSession(session);
      commands.handleNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: session.currentTrackPath,
          playing: false,
          playWhenReady: false,
          processingState: 'completed',
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
          stopAfterCurrentTrack: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await commands.handleSessionCompleted(session.id);
      expect(native.prepared, isEmpty);
      expect(native.played, isEmpty);
      expect(session.currentTrackPath, catalog.tracks.first.path);
      expect(session.state.processingState, ProcessingState.completed);
    },
  );

  PlaybackSession register(
    String id, {
    bool playing = false,
    bool queue = false,
  }) {
    final session = PlaybackSession(
      id: id,
      currentTrackPath: catalog.tracks.first.path,
      loopMode: SessionLoopMode.crossSequential,
      nonSingleLoopMode: SessionLoopMode.crossSequential,
      volume: 1,
      createdAt: DateTime(2026),
      state: PlayerState(playing, ProcessingState.ready),
      customQueueTracks: catalog.tracks,
      playbackQueue: queue
          ? PlaybackQueueDefinition(
              name: id,
              entries: [
                PlaybackQueueEntry(
                  id: 'entry',
                  kind: PlaybackQueueEntryKind.work,
                  title: id,
                  tracks: catalog.tracks,
                ),
              ],
            )
          : null,
    );
    playback.registerSession(session);
    return session;
  }

  test('Android media controls send only the current timed cue and clears gaps', () async {
    final session = register('widget', playing: true);
    final path = session.currentTrackPath;
    subtitleTrack = SubtitleTrack(
      sourcePath: 'test.srt',
      cues: const [
        SubtitleCue(start: Duration.zero, end: Duration(seconds: 2), text: 'Rain'),
        SubtitleCue(start: Duration(seconds: 3), end: Duration(seconds: 5), text: 'Wind'),
      ],
    );
    await subtitles.load(path);
    native.targets.add((sessionId: session.id, path: path));
    await Future<void>.delayed(Duration.zero);
    for (final second in [1, 2, 3, 4]) {
      session.setOptimisticPosition(Duration(seconds: second));
      commands.handleSessionPositionChanged(session, session.position);
    }
    expect(native.playbackCues, ['Rain', null, 'Wind']);
    native.targets.add(null);
    await Future<void>.delayed(Duration.zero);
    session.setOptimisticPosition(Duration.zero);
    commands.handleSessionPositionChanged(session, session.position);
    expect(native.playbackCues, hasLength(3));
  });

  test(
    'chapter queue preparation keeps identity separate from transport',
    () async {
      const stream = 'https://v.weeab0o.xyz/chapters.m3u8';
      catalog.tracks
        ..clear()
        ..addAll([
          for (final start in [1000, 3000])
            MusicTrack(
              path: '$stream#eara-chapter=$start,${start + 2000}',
              displayName: 'Chapter $start',
              groupKey: 'work',
              groupTitle: 'Work',
              groupSubtitle: '',
              isSingle: false,
              remoteMetadataKind: MusicTrack.remoteMetadataKindJapaneseAsmr,
            ),
        ]);
      final session = register('chapters');
      expect(
        await commands.prepareSession(
          session,
          nextPath: session.currentTrackPath,
        ),
        true,
      );
      final queue = native.lastPreparedQueue!;
      expect(queue.map((item) => item['uri']), [stream, stream]);
      expect(queue.map((item) => item['path']).toSet(), hasLength(2));
      expect(queue.map((item) => item['clipStartMs']), [1000, 3000]);
      expect(queue.map((item) => item['clipEndMs']), [3000, 5000]);
      expect(queue.first['httpHeaders'], {
        'Referer': 'https://japaneseasmr.com/',
      });
    },
  );

  test(
    'blocked session preparation does not delay another session play and pause',
    () async {
      final first = register('a');
      final second = register('b');
      final release = Completer<void>();
      native.blocked['a'] = release.future;
      var firstFinished = false;
      final firstPreparation = commands
          .prepareSession(first, nextPath: first.currentTrackPath)
          .then((result) {
            firstFinished = true;
            return result;
          });
      await native.startedFor('a').future;

      expect(
        await commands.prepareSession(
          second,
          nextPath: second.currentTrackPath,
        ),
        true,
      );
      expect(await commands.pauseSession(second), true);
      expect(native.played, ['b']);
      expect(native.paused, ['b']);
      expect(firstFinished, false);
      release.complete();
      expect(await firstPreparation, true);
      expect(native.played, ['b', 'a']);
    },
  );

  test(
    'track stop at countdown expiry during preparation arms before native play',
    () async {
      final session = register('preparing');
      final release = Completer<void>();
      native.blocked[session.id] = release.future;
      var ready = false;
      final calls = <String>[];
      timer.attachRuntime(
        hasPlayingSession: () => false,
        sessions: () => playback.sessions.values,
        pauseSession: commands.pauseSession,
        activateAudioSession: () async => true,
        resumeSession: (_) async => false,
        onStateChanged: () {},
        onRuntimeRestored: () {},
        applyFadeMultiplier: (_) {},
        setNativeTrackStop: (id, enabled) async {
          calls.add('$enabled:$ready');
          if (!ready) return false;
          expect(native.played, isEmpty);
          session.nativeStopAfterCurrentTrack = enabled;
          native.trackStops[id] = enabled;
          return true;
        },
      );
      final preparing = commands.prepareSession(
        session,
        nextPath: session.currentTrackPath,
      );
      await native.startedFor(session.id).future;
      timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
      timer.startCountdown();
      timer.setStopAfterCurrentTrack(true);
      timerService.timerEndsAt = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await timer.pendingTrackStopSync;
      expect(timer.stopsAfterCurrentTrack(session.id), true);
      expect(calls, isEmpty);
      ready = true;
      release.complete();
      expect(await preparing, true);
      expect(native.played, [session.id]);
      expect(calls, ['true:true']);
      expect(timer.stopsAfterCurrentTrack(session.id), true);
    },
  );

  test(
    'queue descriptor cache survives progress and repositions duplicate tracks without re-reading covers',
    () async {
      final session = register('a', queue: true);
      final firstRequest = commands.nativePlaybackQueueFor(
        session,
        currentPath: session.currentTrackPath,
      );
      final concurrentRequest = commands.nativePlaybackQueueFor(
        session,
        currentPath: session.currentTrackPath,
      );
      final first = await firstRequest;
      expect(await concurrentRequest, same(first));
      final coverReads = catalog.coverReads;
      session.setOptimisticPosition(const Duration(seconds: 30));
      session.volume = 0.5;
      session.currentQueueIndex = 1;

      expect(
        await commands.nativePlaybackQueueFor(
          session,
          currentPath: session.currentTrackPath,
        ),
        same(first),
      );
      expect(
        commands.nativePlaybackQueueStartIndexFor(
          session,
          currentPath: session.currentTrackPath,
        ),
        1,
      );
      expect(catalog.coverReads, coverReads);
      expect(catalog.groupReads, 0);
    },
  );

  test(
    'paused track selection performs no native preparation or cover work',
    () async {
      final session = register('a');
      session.setOptimisticPosition(const Duration(seconds: 22));
      expect(
        await commands.prepareSession(
          session,
          nextPath: catalog.tracks.last.path,
          targetQueueIndex: 1,
          autoPlay: false,
        ),
        true,
      );
      expect(native.prepared, isEmpty);
      expect(native.played, isEmpty);
      expect(native.paused, isEmpty);
      expect(catalog.coverReads, 0);
      expect(session.loadedPath, isNull);
      expect(session.currentQueueIndex, 1);
      expect(session.position, Duration.zero);
      expect(session.playbackRequested, false);
    },
  );

  test(
    'an idle preparation snapshot still starts the requested playback',
    () async {
      native.coldPreparation = true;
      final session = register('a');
      session.setOptimisticPosition(const Duration(seconds: 22));
      final overlays = <List<String>>[];
      final subscription = playback.catalogStates.listen((state) {
        overlays.add(state.nowPlayingSessions.map((s) => s.id).toList());
      });
      addTearDown(subscription.cancel);
      final prepareRelease = Completer<void>();
      final playRelease = Completer<void>();
      native.blocked['a'] = prepareRelease.future;
      native.blockedPlay['a'] = playRelease.future;
      final preparation = commands.prepareSession(
        session,
        nextPath: session.currentTrackPath,
      );
      await native.startedFor('a').future;
      prepareRelease.complete();
      await native.playStartedFor('a').future;
      try {
        expect(session.state.processingState, ProcessingState.idle);
        expect(session.isLoading, false);
        expect(session.isPlaybackLoading, false);
        expect(session.playbackRequested, true);
        expect(playback.catalogState.nowPlayingSessions.map((s) => s.id), [
          'a',
        ]);
        expect(overlays.skipWhile((ids) => ids.isEmpty), everyElement(['a']));
      } finally {
        playRelease.complete();
        expect(await preparation, true);
      }
      expect(native.prepared, ['a']);
      expect(native.played, ['a']);
      expect(native.startPositions, [const Duration(seconds: 22)]);
      expect(session.playbackRequested, true);
    },
  );

  test(
    'a cold paused session keeps its seek point without starting native work',
    () async {
      final session = register('a');
      session.setOptimisticPosition(const Duration(seconds: 22));
      expect(await commands.pauseSession(session), true);
      expect(
        await commands.prepareSession(
          session,
          nextPath: session.currentTrackPath,
          autoPlay: false,
        ),
        true,
      );
      expect(native.prepared, isEmpty);
      expect(native.paused, isEmpty);
      expect(session.position, const Duration(seconds: 22));
      expect(session.loadedPath, isNull);
      expect(playback.hasPlaybackToKeepAlive, false);
    },
  );

  test(
    'restore keeps every paused definition without resolving native queues',
    () async {
      final first = register('a');
      final second = register('b');
      final release = Completer<void>();
      native.blocked['a'] = release.future;
      final restoration = commands.restorePersistedRuntime([
        first,
        second,
      ], focusedSessionId: first.id);
      await restoration;
      expect(native.prepared, isEmpty);
      expect(catalog.coverReads, 0);
      expect(native.played, isEmpty);
      release.complete();
      expect(first.effectivePlaying, false);
      expect(second.effectivePlaying, false);
    },
  );

  test(
    'editing a prepared queue uses updateQueue without changing repeat mode through transport',
    () async {
      final session = register('a', playing: true, queue: true);
      session.loadedPath = session.currentTrackPath;
      await commands.syncPlaybackQueueSession(session);
      expect(native.queueUpdates, ['a']);
      expect(native.lastQueueRevision, session.queueVersion);
      expect(native.played, isEmpty);
      expect(native.paused, isEmpty);
    },
  );

  test('reconnect skips redundant UI notifications when native state is idle', () async {
    var notifyCount = 0;
    var syncCount = 0;
    final tracked = PlaybackCommandCoordinator(
      library: catalog,
      playback: playback,
      timer: timer,
      notifications: notifications,
      asmrPlaybackCacheEnabled: () => false,
      audioPaths: _Paths(),
      subtitles: subtitles,
      activateAudioSession: () async => true,
      asmrPlaybackCacheService: AsmrPlaybackCacheService(),
      notifyPlaybackChanged: () => notifyCount++,
      syncNotificationState: ({bool immediateUnifiedSync = false}) =>
          syncCount++,
    );
    addTearDown(tracked.dispose);
    final session = register('a');
    native.runtimeSnapshots = [
      NativePlaybackSnapshot(
        sessionId: session.id,
        path: catalog.tracks.first.path,
        playing: false,
        playWhenReady: false,
        processingState: 'idle',
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
      ),
    ];

    await tracked.reconcileNativeRuntime();
    expect(notifyCount, 0);
    expect(syncCount, 0);

    native.runtimeSnapshots = [
      NativePlaybackSnapshot(
        sessionId: session.id,
        path: catalog.tracks.first.path,
        playing: true,
        playWhenReady: true,
        processingState: 'ready',
        position: const Duration(seconds: 5),
        bufferedPosition: const Duration(seconds: 10),
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
      ),
    ];

    await tracked.reconcileNativeRuntime();
    expect(notifyCount, 1);
    expect(syncCount, 1);
  });

  test('reconnect ignores stale idle native definitions', () async {
    final session = register('a');
    session.currentTrackPath = catalog.tracks.last.path;
    session.volume = 0.35;
    session.setOptimisticPosition(const Duration(seconds: 22));
    native.runtimeSnapshots = [
      NativePlaybackSnapshot(
        sessionId: session.id,
        path: catalog.tracks.first.path,
        playing: false,
        playWhenReady: false,
        processingState: 'idle',
        position: const Duration(seconds: 9),
        bufferedPosition: Duration.zero,
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
      ),
    ];

    await commands.reconcileNativeRuntime();

    expect(session.currentTrackPath, catalog.tracks.last.path);
    expect(session.position, const Duration(seconds: 22));
    expect(session.volume, 0.35);
    expect(session.loadedPath, isNull);
    expect(native.prepared, isEmpty);
    expect(catalog.coverReads, 0);
  });

  test(
    'reconnect settles active session when native stopped and returned empty bundle',
    () async {
      var notifyCount = 0;
      var syncCount = 0;
      var audibleChanges = 0;
      final tracked = PlaybackCommandCoordinator(
        library: catalog,
        playback: playback,
        timer: timer,
        notifications: notifications,
        audioPaths: _Paths(),
        subtitles: subtitles,
        activateAudioSession: () async => true,
        asmrPlaybackCacheService: AsmrPlaybackCacheService(),
        asmrPlaybackCacheEnabled: () => false,
        notifyPlaybackChanged: () => notifyCount++,
        syncNotificationState: ({bool immediateUnifiedSync = false}) =>
            syncCount++,
        onAudiblePlaybackChanged: () => audibleChanges++,
      );
      addTearDown(tracked.dispose);
      final session = register('a');
      session.loadedPath = catalog.tracks.first.path;
      session.setOptimisticPosition(const Duration(seconds: 42));
      tracked.handleNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: catalog.tracks.first.path,
          playing: true,
          playWhenReady: true,
          processingState: 'ready',
          position: const Duration(seconds: 42),
          bufferedPosition: const Duration(seconds: 50),
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
        ),
      );
      expect(session.state.playing, isTrue);
      expect(session.playbackRequested, isTrue);
      expect(audibleChanges, 1);

      native.runtimeSnapshots = const [];
      await tracked.reconcileNativeRuntime();

      expect(session.state.playing, isFalse);
      expect(session.playbackRequested, isFalse);
      expect(session.state.processingState, ProcessingState.idle);
      expect(session.loadedPath, isNull);
      expect(session.position, const Duration(seconds: 42));
      expect(audibleChanges, 2);
      expect(notifyCount, 1);
      expect(syncCount, 1);
    },
  );

  test(
    'reconnect settles active session retired to idle and stays idempotent across event order',
    () async {
      final session = register('a');
      session.loadedPath = catalog.tracks.first.path;
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      final idleSnapshot = NativePlaybackSnapshot(
        sessionId: session.id,
        path: catalog.tracks.last.path,
        playing: false,
        playWhenReady: false,
        processingState: 'idle',
        position: const Duration(seconds: 31),
        bufferedPosition: const Duration(seconds: 31),
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
      );
      native.runtimeSnapshots = [idleSnapshot];

      await commands.reconcileNativeRuntime();

      expect(session.state.playing, isFalse);
      expect(session.playbackRequested, isFalse);
      expect(session.state.processingState, ProcessingState.idle);
      expect(session.currentTrackPath, catalog.tracks.last.path);
      expect(session.position, const Duration(seconds: 31));
      expect(session.loadedPath, isNull);

      // Replaying the same idle event from EventChannel after reconcile is a no-op.
      commands.handleNativeSnapshot(idleSnapshot);
      expect(session.playbackRequested, isFalse);
      expect(session.position, const Duration(seconds: 31));

      // Reverse order: EventChannel idle arrives while reconcile snapshot is in flight.
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      final gate = Completer<void>();
      native.blockedSnapshot = gate.future;
      final reconciling = commands.reconcileNativeRuntime();
      await Future<void>.delayed(Duration.zero);
      commands.handleNativeSnapshot(idleSnapshot);
      expect(session.playbackRequested, isFalse);
      gate.complete();
      await reconciling;
      expect(session.playbackRequested, isFalse);
      expect(session.position, const Duration(seconds: 31));
    },
  );

  test(
    'reconnect does not cancel playback started while snapshot is in flight',
    () async {
      final session = register('a');
      session.loadedPath = catalog.tracks.first.path;
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      final gate = Completer<void>();
      native.blockedSnapshot = gate.future;
      native.runtimeSnapshots = const [];

      final reconciling = commands.reconcileNativeRuntime();
      await Future<void>.delayed(Duration.zero);

      final started = await commands.startSession(
        session,
        shouldStartTriggerCountdown: false,
      );
      expect(started, isTrue);
      expect(session.playbackRequested, isTrue);

      gate.complete();
      await reconciling;

      expect(session.state.playing, isTrue);
      expect(session.playbackRequested, isTrue);
    },
  );

  test(
    'reconnect does not cancel silent showLoading=false autoPlay preparation in flight',
    () async {
      final session = register('a');
      // Phase 1: before native prepare starts (pendingNativeTrackPath == null,
      // isLoading == false, isPlaybackStarting == true, state.playing == false).
      session.beginPreparation(showLoading: false, autoPlay: true);
      expect(session.isLoading, isFalse);
      expect(session.pendingNativeTrackPath, isNull);
      expect(session.isPlaybackStarting, isTrue);

      native.runtimeSnapshots = [
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: catalog.tracks.first.path,
          playing: false,
          playWhenReady: false,
          processingState: 'idle',
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
        ),
      ];
      await commands.reconcileNativeRuntime();
      expect(session.isPlaybackStarting, isTrue);

      native.runtimeSnapshots = const [];
      await commands.reconcileNativeRuntime();
      expect(session.isPlaybackStarting, isTrue);

      // Phase 2: full prepareAndPlay(showLoading: false) while blocked in native.
      final prepareGate = Completer<void>();
      native.blocked[session.id] = prepareGate.future;
      final preparing = commands.prepareAndPlay(
        session,
        nextPath: catalog.tracks.first.path,
        showLoading: false,
      );
      await native.startedFor(session.id).future;
      expect(session.isLoading, isFalse);
      expect(session.isPlaybackStarting, isTrue);

      native.runtimeSnapshots = [
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: catalog.tracks.first.path,
          playing: false,
          playWhenReady: false,
          processingState: 'idle',
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
        ),
      ];
      await commands.reconcileNativeRuntime();
      expect(session.isPlaybackStarting, isTrue);

      native.runtimeSnapshots = const [];
      await commands.reconcileNativeRuntime();
      expect(session.isPlaybackStarting, isTrue);

      prepareGate.complete();
      expect(await preparing, isTrue);
      expect(session.state.playing, isTrue);
      expect(session.playbackRequested, isTrue);
    },
  );

  test(
    'Android audioDeviceDisconnected event between prepare and play cancels start while allowing later manual play',
    () async {
      final session = register('a');
      final fadeGate = Completer<void>();
      native.blockedFade[session.id] = fadeGate.future;

      final preparing = commands.prepareAndPlay(
        session,
        nextPath: catalog.tracks.first.path,
      );
      await native.fadeStartedFor(session.id).future;
      expect(native.prepared, [session.id]);
      expect(native.played, isEmpty);
      expect(session.playbackRequested, isTrue);

      // Headphones disconnect after native prepare succeeded (holdPlaybackStart)
      // and before Dart submits the follow-up native play command.
      commands.handleNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          playing: false,
          playWhenReady: false,
          processingState: 'idle',
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
          audioDeviceDisconnectedSessionIds: [session.id],
        ),
      );
      expect(session.playbackRequested, isFalse);
      expect(session.state.playing, isFalse);

      fadeGate.complete();
      expect(await preparing, isFalse);
      expect(native.played, isEmpty);
      expect(session.playbackRequested, isFalse);
      expect(session.playbackError, isNull);

      // Explicit user playback after disconnect still works normally.
      native.blockedFade.clear();
      final restarted = await commands.startSession(
        session,
        shouldStartTriggerCountdown: false,
      );
      expect(restarted, isTrue);
      expect(native.played, [session.id]);
      expect(session.state.playing, isTrue);
      expect(session.playbackRequested, isTrue);
    },
  );

  test(
    'reconnect keeps active session unchanged when snapshot fails and rejects malformed bundles',
    () async {
      final session = register('a');
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      native.snapshotOverride = const NativeFailure(
        'Malformed bundle',
        code: NativeErrorCode.platformError,
      );

      await commands.reconcileNativeRuntime();
      expect(session.state.playing, isTrue);
      expect(session.playbackRequested, isTrue);

      expect(
        () => NativePlaybackBundleSnapshot.fromMap(const {'focusedSessionId': 'a'}),
        throwsFormatException,
      );
      expect(
        () => NativePlaybackBundleSnapshot.fromMap(const {
          'sessions': ['not-a-map'],
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'prepareAndPlay and startSession settle paused without retry on audio_device_disconnected',
    () async {
      final session = register('a');
      native.prepareFailure = const NativeFailure(
        'Playback was cancelled because the audio device disconnected.',
        code: audioDeviceDisconnectedCode,
      );

      final prepared = await commands.prepareAndPlay(
        session,
        nextPath: catalog.tracks.first.path,
      );
      expect(prepared, isFalse);
      expect(native.prepared, [session.id]);
      expect(session.playbackRequested, isFalse);
      expect(session.playbackError, isNull);

      native.prepareFailure = null;
      session.loadedPath = catalog.tracks.first.path;
      native.playFailure = const NativeFailure(
        'Playback was cancelled because the audio device disconnected.',
        code: audioDeviceDisconnectedCode,
      );

      final started = await commands.startSession(
        session,
        shouldStartTriggerCountdown: false,
      );
      expect(started, isFalse);
      expect(native.played, [session.id]);
      expect(native.prepared, [session.id]);
      expect(session.playbackRequested, isFalse);
      expect(session.playbackError, isNull);
    },
  );

  test('cold queue replacement resets the previous track progress', () async {
    final session = register('a', queue: true);
    session.setOptimisticPosition(const Duration(seconds: 22));
    session.setOptimisticDuration(const Duration(minutes: 5));
    session.playbackQueue = session.playbackQueue!.copyWith(
      entries: [
        PlaybackQueueEntry(
          id: 'replacement',
          kind: PlaybackQueueEntryKind.track,
          title: 'Replacement',
          tracks: [catalog.tracks.last],
        ),
      ],
    );
    session.currentQueueIndex = -1;

    await commands.syncPlaybackQueueSession(session);

    expect(session.currentTrackPath, catalog.tracks.last.path);
    expect(session.position, Duration.zero);
    expect(session.duration, catalog.tracks.last.duration);
    expect(native.prepared, isEmpty);
    expect(native.queueUpdates, isEmpty);
  });

  test('repeat and shuffle changes reuse the same queue descriptors', () async {
    final session = register('a', queue: true)
      ..loadedPath = catalog.tracks.first.path;
    final descriptors = await commands.nativePlaybackQueueFor(
      session,
      currentPath: session.currentTrackPath,
    );
    final coverReads = catalog.coverReads;
    for (final mode in [
      SessionLoopMode.crossRandom,
      SessionLoopMode.crossOnce,
      SessionLoopMode.crossRandomOnce,
      SessionLoopMode.crossSequential,
    ]) {
      session.loopMode = mode;
      await commands.synchronizeLoopMode(session, mode);
      expect(session.nativePlaybackQueueCache, same(descriptors));
      expect(catalog.coverReads, coverReads);
    }
    expect(native.queueUpdates, isEmpty);
    expect(native.repeatUpdates, 4);
  });

  test('a late failed play cannot restart a paused session', () async {
    final session = register('a')..loadedPath = catalog.tracks.first.path;
    final release = Completer<void>();
    native.blockedPlay['a'] = release.future;
    final start = commands.startSession(
      session,
      shouldStartTriggerCountdown: false,
    );
    await native.playStartedFor('a').future;
    expect(await commands.pauseSession(session), true);

    release.completeError(StateError('The old source failed.'));

    expect(await start, false);
    expect(native.prepared, isEmpty);
    expect(native.played, ['a']);
    expect(session.playbackRequested, false);
    expect(session.isLoading, false);
  });

  for (final clear in [false, true]) {
    test(
      'global ${clear ? 'clear' : 'pause'} cancels preparation before its native command finishes',
      () async {
        final session = register('a');
        final prepareRelease = Completer<void>();
        final commandRelease = Completer<void>();
        native.blocked['a'] = prepareRelease.future;
        if (clear) {
          native.blockedClearAll = commandRelease.future;
        } else {
          native.blockedPauseAll = commandRelease.future;
        }
        final preparation = commands.prepareSession(
          session,
          nextPath: session.currentTrackPath,
        );
        await native.startedFor('a').future;
        final generation = session.loadGeneration;
        final cancellation = clear
            ? playback.clearAllSessions()
            : playback.pauseAllSessions();
        expect(session.loadGeneration, greaterThan(generation));
        expect(session.isLoading, false);

        prepareRelease.complete();
        expect(await preparation, false);
        expect(native.played, isEmpty);

        commandRelease.complete();
        expect(await cancellation, true);
        if (clear) {
          expect(playback.hasSession(session.id), false);
        } else {
          expect(session.playbackRequested, false);
        }
      },
    );
  }

  test('a newer play intent survives an older global pause result', () async {
    final session = register('a')..loadedPath = catalog.tracks.first.path;
    final release = Completer<void>();
    native.blockedPauseAll = release.future;
    final pause = playback.pauseAllSessions();
    expect(
      await commands.startSession(session, shouldStartTriggerCountdown: false),
      true,
    );

    release.complete();
    expect(await pause, true);
    expect(session.playbackRequested, true);
  });

  test(
    'global clear keeps sessions registered after it was requested',
    () async {
      final first = register('a');
      final release = Completer<void>();
      native.blockedClearAll = release.future;
      final clear = playback.clearAllSessions();
      final second = register('b');

      release.complete();
      expect(await clear, true);
      expect(playback.hasSession(first.id), false);
      expect(playback.sessionById(second.id), same(second));
    },
  );

  test(
    'adding to an empty queue keeps a removed current item until advance',
    () async {
      final session = register('a', playing: true, queue: true)
        ..loadedPath = catalog.tracks.first.path;
      final originalPath = session.currentTrackPath;
      await playback.removePlaybackQueueEntry(session.id, 'entry');
      expect(session.playbackQueue!.expandedTracks, isEmpty);
      expect(session.hasDetachedQueueTrack, true);

      await commands.pauseSession(session);
      session.setOptimisticPosition(const Duration(seconds: 22));
      expect(session.loadedPath, isNull);
      native.queueUpdates.clear();

      await playback.addTrackToPlaybackQueue(session.id, catalog.tracks[2]);

      expect(session.currentTrackPath, originalPath);
      expect(session.currentQueueIndex, 0);
      expect(session.hasDetachedQueueTrack, true);
      expect(session.customQueueTracks!.map((track) => track.path), [
        originalPath,
        catalog.tracks[2].path,
      ]);
      expect(native.prepared, isEmpty);
      expect(native.played, isEmpty);
      expect(native.queueUpdates, isEmpty);
      expect(session.position, const Duration(seconds: 22));
      expect(
        commands.resolveAdvance(session, forward: true)?.path,
        catalog.tracks[2].path,
      );
    },
  );

  test(
    'Android completion does not ask Flutter to start another track',
    () async {
      var completionCallbacks = 0;
      playback.attachSessionRuntime(
        onSessionRegistered: (_) {},
        onSessionsReordered: () {},
        onSessionStateChanged: () {},
        onSessionCompleted: (_) {
          completionCallbacks++;
        },
      );
      final session = register('native-completion', playing: true, queue: true);
      commands.handleNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: session.currentTrackPath,
          playing: false,
          playWhenReady: false,
          processingState: 'completed',
          position: const Duration(minutes: 1),
          bufferedPosition: const Duration(minutes: 1),
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(completionCallbacks, 0);
      expect(session.state.processingState, ProcessingState.completed);
      expect(session.isAdvancingAfterCompletion, false);
      expect(native.played, isEmpty);
    },
  );

  test(
    'Android reconciles a detached duplicate without rewriting the queue',
    () async {
      final session = register('native-handoff', playing: true, queue: true);
      final first = catalog.tracks.first;
      final repeated = [first, first];
      session.playbackQueue = PlaybackQueueDefinition(
        name: session.id,
        entries: [
          PlaybackQueueEntry(
            id: 'repeated',
            kind: PlaybackQueueEntryKind.work,
            title: first.displayName,
            tracks: repeated,
          ),
        ],
      );
      session
        ..customQueueTracks = [first, ...repeated]
        ..hasDetachedQueueTrack = true;
      final queue = await commands.nativePlaybackQueueFor(
        session,
        currentPath: first.path,
      );
      expect(queue.map((item) => item['playOnceBeforeQueue']), [
        true,
        null,
        null,
      ]);

      final reconnected = NativePlaybackSnapshot.fromMap({
        'sessionId': session.id,
        'path': first.path,
        'playing': true,
        'playWhenReady': true,
        'processingState': 'ready',
        'positionMs': 3000,
        'queueIndex': 1,
        'discardedQueuePrefix': true,
      });
      commands.handleNativeSnapshot(reconnected);
      commands.handleNativeSnapshot(reconnected);

      expect(session.hasDetachedQueueTrack, false);
      expect(session.customQueueTracks, repeated);
      expect(session.currentQueueIndex, 1);
      expect(session.position, const Duration(seconds: 3));
      expect(native.queueUpdates, isEmpty);
    },
  );
  test(
    'cold recovery stores the current duplicate occurrence without playback',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final session = register('a', queue: true)
        ..currentQueueIndex = 1
        ..volume = 0.4;
      session.setOptimisticPosition(const Duration(seconds: 22));
      await commands.synchronizePausedRecovery(session);
      expect(native.deferredPrepared, ['a']);
      expect(native.lastPreparedQueueIndex, 1);
      expect(native.lastPreparedVolume, 0.4);
      expect(native.startPositions, [const Duration(seconds: 22)]);
      expect(native.played, isEmpty);
      expect(session.loadedPath, isNull);
      final coverReads = catalog.coverReads;
      session.volume = 0.6;
      await commands.synchronizePausedRecovery(session);
      expect(native.lastPreparedVolume, 0.6);
      expect(catalog.coverReads, coverReads);
    },
  );

  test(
    'empty cold queues remove recovery without registering a stale track',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final session = register('a', queue: true)
        ..playbackQueue = PlaybackQueueDefinition(
          name: 'empty',
          entries: const [],
        );
      await commands.synchronizePausedRecovery(session);
      expect(native.removed, ['a']);
      expect(native.prepared, isEmpty);
      expect(catalog.coverReads, 0);
    },
  );

  test(
    'completed cold recovery restarts from zero without changing its saved progress',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final session = register('completed', queue: true);
      session.setOptimisticPosition(const Duration(minutes: 2));
      session.setOptimisticDuration(const Duration(minutes: 2));
      session.setOptimisticState(
        playing: false,
        processingState: ProcessingState.completed,
      );
      await commands.synchronizePausedRecovery(session);
      expect(native.deferredPrepared, ['completed']);
      expect(native.startPositions, [Duration.zero]);
      expect(native.played, isEmpty);
      expect(session.lastKnownPosition, const Duration(minutes: 2));
      expect(session.duration, const Duration(minutes: 2));
      expect(session.state.processingState, ProcessingState.completed);
      expect(session.loadedPath, isNull);
    },
  );

  test(
    'Windows and playing sessions do not publish cold recovery definitions',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final session = register('a', queue: true);
      await commands.synchronizePausedRecovery(session);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      session.setOptimisticState(playing: true);
      await commands.synchronizePausedRecovery(session);
      expect(native.prepared, isEmpty);
      expect(catalog.coverReads, 0);
    },
  );

  test(
    'Android paused track switch advances transportCommandId to ignore stale pause snapshot',
    () async {
      native.handlesQueueCompletionValue = true;
      final session = register('android-pause', playing: true)
        ..loadedPath = catalog.tracks.first.path
        ..setOptimisticPosition(const Duration(seconds: 25));

      expect(
        await commands.prepareSession(
          session,
          nextPath: catalog.tracks[2].path,
          autoPlay: false,
        ),
        isTrue,
      );
      expect(session.currentTrackPath, catalog.tracks[2].path);
      expect(session.position, Duration.zero);
      expect(native.lastPauseCommandId, greaterThan(0));

      // Deliver a late pause snapshot from Android carrying the old pause command ID.
      commands.handleNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: session.id,
          path: catalog.tracks.first.path,
          playing: false,
          playWhenReady: false,
          processingState: 'ready',
          position: const Duration(seconds: 25),
          bufferedPosition: Duration.zero,
          volume: 1,
          boostGain: 1,
          channelSwapEnabled: false,
          transportCommandId: native.lastPauseCommandId,
        ),
      );

      expect(session.currentTrackPath, catalog.tracks[2].path);
      expect(session.position, Duration.zero);
    },
  );

  test(
    'yielding nativePlaybackQueueFor recovers non-empty queue on concurrent coverGeneration bump',
    () async {
      final session = register('yield-cover', queue: true);
      var triggered = false;
      Future<List<Map<String, Object?>>>? concurrentRequest;
      catalog.onCoverRead = () {
        if (triggered) return;
        triggered = true;
        final spin = Stopwatch()..start();
        while (spin.elapsedMicroseconds < 3000) {}
        Future<void>.microtask(() {
          catalog.coverGenerationValue++;
          concurrentRequest = commands.nativePlaybackQueueFor(
            session,
            currentPath: session.currentTrackPath,
          );
        });
      };

      final first = await commands.nativePlaybackQueueFor(
        session,
        currentPath: session.currentTrackPath,
      );
      expect(triggered, isTrue);
      expect(first, hasLength(catalog.tracks.length));
      expect(concurrentRequest, isNotNull);
      expect(await concurrentRequest!, hasLength(catalog.tracks.length));
    },
  );

  test(
    'remote source httpHeaders survive isolate queue building and invalidate cache on change',
    () async {
      addTearDown(RemoteSourceHeaderRegistry.instance.clear);
      const lanStream = 'http://192.168.1.20:42871/api/v1/stream/file1/track.mp3';
      const davStream = 'http://192.168.1.30:5005/Audio/work/01.mp3';
      RemoteSourceHeaderRegistry.instance.replaceAll([
        RemoteSourceHeaderRule.bearerToken(
          id: 'lan-1',
          baseUri: Uri.parse('http://192.168.1.20:42871'),
          token: '123456',
        ),
        RemoteSourceHeaderRule.basicAuth(
          id: 'dav-1',
          baseUri: Uri.parse('http://192.168.1.30:5005/Audio/'),
          username: 'alice',
          password: 'secret',
        ),
      ]);
      catalog.tracks
        ..clear()
        ..addAll([
          MusicTrack(
            path: lanStream,
            displayName: 'LAN Track',
            groupKey: 'remote-work:lan-1::w1',
            groupTitle: 'LAN Work',
            groupSubtitle: '',
            isSingle: false,
            remoteMetadataKind: MusicTrack.remoteMetadataKindRemoteSource,
          ),
          MusicTrack(
            path: davStream,
            displayName: 'WebDAV Track',
            groupKey: 'remote-work:dav-1::w2',
            groupTitle: 'DAV Work',
            groupSubtitle: '',
            isSingle: false,
            remoteMetadataKind: MusicTrack.remoteMetadataKindRemoteSource,
          ),
        ]);
      final session = register('remote-headers', queue: true);
      expect(
        await commands.prepareSession(
          session,
          nextPath: lanStream,
        ),
        true,
      );
      final queue1 = native.lastPreparedQueue!;
      expect(queue1[0]['httpHeaders'], {
        HttpHeaders.authorizationHeader: 'Bearer 123456',
      });

      final davSession = PlaybackSession(
        id: 'remote-headers-dav',
        currentTrackPath: davStream,
        loopMode: SessionLoopMode.folderSequential,
        nonSingleLoopMode: SessionLoopMode.folderSequential,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.idle),
        customQueueTracks: [catalog.tracks[1]],
      );
      playback.registerSession(davSession);
      expect(
        await commands.prepareSession(
          davSession,
          nextPath: davStream,
        ),
        true,
      );
      expect(native.lastPreparedQueue!.single['httpHeaders'], {
        HttpHeaders.authorizationHeader: 'Basic YWxpY2U6c2VjcmV0',
      });

      // Updating token in registry invalidates the cached native queue headers.
      RemoteSourceHeaderRegistry.instance.upsertRule(
        RemoteSourceHeaderRule.bearerToken(
          id: 'lan-1',
          baseUri: Uri.parse('http://192.168.1.20:42871'),
          token: '654321',
        ),
      );
      final queue2 = await commands.nativePlaybackQueueFor(
        session,
        currentPath: lanStream,
      );
      expect(queue2, hasLength(2));
      expect(queue2[0]['httpHeaders'], {
        HttpHeaders.authorizationHeader: 'Bearer 654321',
      });
      expect(queue2[1]['httpHeaders'], {
        HttpHeaders.authorizationHeader: 'Basic YWxpY2U6c2VjcmV0',
      });
    },
  );

  for (final (source, path, kind) in [
    ('local', '/work/replay.mp3', null),
    (
      'ASMR',
      'https://example.com/replay.mp3',
      MusicTrack.remoteMetadataKindAsmrOne,
    ),
  ]) {
    test('direct playback restarts a completed $source track', () async {
      final track = MusicTrack(
        path: path,
        displayName: 'Replay',
        groupKey: 'work',
        groupTitle: 'Work',
        groupSubtitle: '',
        isSingle: false,
        remoteMetadataKind: kind,
      );
      const duration = Duration(minutes: 1);

      final played = await playback.playDirect(
        [track],
        loopMode: SessionLoopMode.folderOnce,
      );
      expect(played, isTrue);
      final session = playback.sessions.values.single;
      commands.handleNativeSnapshot(
        native
            ._snapshot(
              session.id,
              commandId: session.transportCommandId,
              processingState: 'completed',
            )
            .copyWith(position: duration, duration: duration),
      );
      expect(session.state.processingState, ProcessingState.completed);
      expect(session.position, duration);

      expect(await playback.playDirect([track]), isTrue);
      expect(playback.sessions.values.single, same(session));
      expect(native.startPositions, [Duration.zero, Duration.zero]);
    });
  }

  test(
    'remote playback resumes, records progress and isolates equal-URL accounts',
    () async {
      addTearDown(RemoteSourceHeaderRegistry.instance.clear);
      final root = Uri.parse('https://dav.example.test/audio/');
      final media = root.resolve('RJ123456/01.flac').toString();
      RemoteSourceHeaderRegistry.instance.replaceAll([
        for (final user in ['alice', 'bob'])
          RemoteSourceHeaderRule.basicAuth(
            id: user,
            baseUri: root,
            username: user,
            password: '',
          ),
      ]);
      MusicTrack trackFor(String sourceId, int resumeAt) => MusicTrack(
        path: PlaybackMediaReference.bindRemoteSource(media, sourceId),
        displayName: 'Track 1',
        groupKey: 'remote-work:$sourceId::work',
        groupTitle: 'Work',
        groupSubtitle: 'RJ123456',
        isSingle: false,
        lastPlayedPosition: Duration(seconds: resumeAt),
        remoteMetadataKind: MusicTrack.remoteMetadataKindRemoteSource,
        remoteMetadata: {
          'remoteSourceId': sourceId,
          'trackRelativePath': '01.flac',
        },
      );
      final alice = trackFor('alice', 10);
      final bob = trackFor('bob', 20);
      final recorded = <(String?, Duration)>[];
      playback
        ..configurePersistence(enabled: true)
        ..attachPersistenceRuntime(
          trackByPath: (_) => null,
          recordPlaybackProgress: () => true,
          restoreRuntime: (_, {String? focusedSessionId}) async {},
          updatePlaybackHistory:
              ({
                required trackPath,
                required position,
                required now,
                required updatePlayedAt,
              }) => null,
          onFocusChanged: (_) {},
          saveRemoteTrackProgress:
              (track, {required position, required playedAt}) async {
                recorded.add((track.remoteSourceId, position));
              },
        );

      expect(
        await playback.playDirect([
          bob,
          alice,
        ], loopMode: SessionLoopMode.crossSequential),
        isTrue,
      );
      expect(native.startPositions.single, const Duration(seconds: 20));
      expect(native.lastPreparedQueue!.map((entry) => entry['uri']), [
        media,
        media,
      ]);
      expect(native.lastPreparedQueue!.map((entry) => entry['path']), [
        bob.path,
        alice.path,
      ]);
      expect(native.lastPreparedQueue!.map((entry) => entry['httpHeaders']), [
        {HttpHeaders.authorizationHeader: 'Basic Ym9iOg=='},
        {HttpHeaders.authorizationHeader: 'Basic YWxpY2U6'},
      ]);
      final session = playback.sessions.values.single;
      session.setOptimisticPosition(const Duration(seconds: 45));
      await playback.flushSessionStatePersistence();
      expect(recorded, contains(('bob', const Duration(seconds: 45))));
      final writeCount = recorded.length;
      await playback.flushSessionStatePersistence();
      expect(recorded, hasLength(writeCount));
      commands.handleNativeSnapshot(
        native
            ._snapshot(
              session.id,
              commandId: session.transportCommandId,
              processingState: 'completed',
            )
            .copyWith(stopAfterCurrentTrack: true),
      );
      expect(session.state.processingState, ProcessingState.completed);
      expect(await playback.playDirect([alice, bob]), isTrue);
      expect(native.startPositions.last, const Duration(seconds: 10));
    },
  );

  test(
    'Android pushes asynchronously resolved cover artwork to native playback and deduplicates unchanged updates',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final coverCompleter = Completer<String?>();
      catalog.pendingCoverFuture = () async {
        final path = await coverCompleter.future;
        catalog.resolvedCoverPath = path;
        return path;
      };
      final track = catalog.tracks.first;

      expect(await playback.playDirect([track]), isTrue);
      expect(native.artworkUpdates, isEmpty);

      coverCompleter.complete('/cache/cover_1.webp');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(native.artworkUpdates, hasLength(1));
      expect(
        native.artworkUpdates.single.artUri,
        Uri.file('/cache/cover_1.webp'),
      );

      // Repeated sync with the same resolved cover is a no-op.
      commands.syncNativePlaybackArtwork();
      expect(native.artworkUpdates, hasLength(1));

      // Changing the cover triggers one new native artwork update.
      catalog.resolvedCoverPath = '/cache/cover_2.webp';
      commands.syncNativePlaybackArtwork();
      expect(native.artworkUpdates, hasLength(2));
      expect(
        native.artworkUpdates.last.artUri,
        Uri.file('/cache/cover_2.webp'),
      );

      // Windows skips native artwork sync because it uses NotificationFacade.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      catalog.resolvedCoverPath = '/cache/cover_3.webp';
      commands.syncNativePlaybackArtwork();
      expect(native.artworkUpdates, hasLength(2));
    },
  );

  test(
    'syncNativePlaybackArtwork runs after preparation finishes if cover resolved during prepareSession',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final coverCompleter = Completer<String?>();
      final prepareGate = Completer<void>();
      catalog.pendingCoverFuture = () async {
        final path = await coverCompleter.future;
        catalog.resolvedCoverPath = path;
        return path;
      };
      final track = catalog.tracks.first;
      final session = register('race-cover');
      native.blocked[session.id] = prepareGate.future;

      final playFuture = commands.prepareAndPlay(
        session,
        nextPath: track.path,
      );
      await native.startedFor(session.id).future;

      // Cover resolves before prepareSession returns and commits session.loadedPath.
      coverCompleter.complete('content://com.doujin.audio.test/covers/1');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(native.artworkUpdates, isEmpty);

      prepareGate.complete();
      expect(await playFuture, isTrue);

      expect(native.artworkUpdates, hasLength(1));
      expect(
        native.artworkUpdates.single.artUri,
        Uri.parse('content://com.doujin.audio.test/covers/1'),
      );
    },
  );
}

class _Persistence extends Fake implements PlaybackPersistenceRepository {
  @override
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  }) async {}

  @override
  Future<void> updateSessionOrder(List<String> sessionIds) async {}
}

class _Paths extends Fake implements ports.PlaybackTrackResolver {
  @override
  String workTitleForTrack(MusicTrack track) => track.groupTitle;
}

class _Catalog implements PlaybackLibraryCatalog {
  final tracks = List.generate(
    30,
    (index) => MusicTrack(
      path: 'https://example.com/track-${index ~/ 2}.mp3',
      displayName: 'Track $index',
      groupKey: 'work',
      groupTitle: 'Work',
      groupSubtitle: '',
      isSingle: false,
    ),
  );
  int coverReads = 0;
  int groupReads = 0;
  int coverGenerationValue = 0;
  String? resolvedCoverPath;
  Future<String?> Function()? pendingCoverFuture;
  void Function()? onCoverRead;
  @override
  int get structureRevision => 0;
  @override
  int get contentRevision => 0;
  @override
  int get coverGeneration => coverGenerationValue;
  @override
  MusicTrack? trackByPath(String path) {
    for (final track in tracks) {
      if (track.path == path) return track;
    }
    return null;
  }

  @override
  List<MusicTrack> tracksInGroup(String groupKey, {int? limit}) {
    groupReads++;
    return tracks;
  }

  @override
  void updateTrackDuration(String trackPath, Duration duration) {}
  @override
  String? resolvedPlaybackCoverPathForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) {
    coverReads++;
    onCoverRead?.call();
    return resolvedCoverPath;
  }

  @override
  Future<String?> playbackCoverPathFutureForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) async => pendingCoverFuture?.call();
}

class _Native extends NativePlaybackRepository {
  final targets = StreamController<PlaybackSubtitleTarget?>.broadcast();
  final playbackCues = <String?>[];
  @override
  Stream<PlaybackSubtitleTarget?> get subtitleTargets => targets.stream;
  @override
  Future<void> updatePlaybackSubtitle(PlaybackSubtitleTarget target, String? text) async {
    playbackCues.add(text);
  }

  bool? handlesQueueCompletionValue;
  int lastPauseCommandId = 0;
  final trackStops = <String, bool>{};
  @override
  bool get handlesQueueCompletion =>
      handlesQueueCompletionValue ?? super.handlesQueueCompletion;
  List<NativePlaybackSnapshot> runtimeSnapshots = [];
  Future<void>? blockedSnapshot;
  NativeResult<NativePlaybackBundleSnapshot>? snapshotOverride;
  NativeResult<NativePlaybackSnapshot>? prepareFailure;
  NativeResult<NativePlaybackSnapshot>? playFailure;
  final blocked = <String, Future<void>>{};
  final blockedPlay = <String, Future<void>>{};
  final blockedFade = <String, Future<void>>{};
  final _started = <String, Completer<void>>{};
  final _playStarted = <String, Completer<void>>{};
  final _fadeStarted = <String, Completer<void>>{};
  bool coldPreparation = false;
  final startPositions = <Duration>[];
  final prepared = <String>[];
  final deferredPrepared = <String>[];
  final removed = <String>[];
  int? lastPreparedQueueIndex;
  List<Map<String, Object?>>? lastPreparedQueue;
  double? lastPreparedVolume;
  final played = <String>[];
  final paused = <String>[];
  final queueUpdates = <String>[];
  final artworkUpdates = <({String sessionId, String path, Uri? artUri})>[];
  final _paths = <String, String>{};
  int lastQueueRevision = 0;
  int repeatUpdates = 0;
  Future<void>? blockedPauseAll;
  Future<void>? blockedClearAll;
  Completer<void> startedFor(String id) =>
      _started.putIfAbsent(id, Completer<void>.new);
  Completer<void> playStartedFor(String id) =>
      _playStarted.putIfAbsent(id, Completer<void>.new);
  Completer<void> fadeStartedFor(String id) =>
      _fadeStarted.putIfAbsent(id, Completer<void>.new);
  @override
  Future<void> dispose() async {}
  @override
  Future<NativeResult<void>> removeSession(String sessionId) async {
    removed.add(sessionId);
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() async {
    await blockedSnapshot;
    return snapshotOverride ??
        NativeSuccess(NativePlaybackBundleSnapshot(sessions: runtimeSnapshots));
  }
  @override
  Future<NativeResult<NativePlaybackSnapshot>> prepareSession({
    required String sessionId,
    required Uri uri,
    required String title,
    String? path,
    String? subtitle,
    Uri? artUri,
    Duration startPosition = Duration.zero,
    double volume = 1,
    bool repeatOne = false,
    bool autoPlay = false,
    double speed = 1,
    NativeAudioEffects? audioEffects,
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
    List<Uri>? candidateUris,
    bool deferPlayerCreation = false,
    bool isTemporary = false,
    bool reuseExistingQueue = false,
  }) async {
    prepared.add(sessionId);
    if (deferPlayerCreation) deferredPrepared.add(sessionId);
    lastPreparedQueueIndex = queueStartIndex;
    lastPreparedQueue = queue;
    lastPreparedVolume = volume;
    _paths[sessionId] = path ?? uri.toString();
    startPositions.add(startPosition);
    final started = startedFor(sessionId);
    if (!started.isCompleted) started.complete();
    await blocked[sessionId];
    if (prepareFailure != null) return prepareFailure!;
    if (deferPlayerCreation) return const NativeSuccess();
    return NativeSuccess(
      _snapshot(sessionId, processingState: coldPreparation ? 'idle' : 'ready'),
    );
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
  }) async {
    played.add(sessionId);
    final started = playStartedFor(sessionId);
    if (!started.isCompleted) started.complete();
    await blockedPlay[sessionId];
    if (playFailure != null) return playFailure!;
    return NativeSuccess(
      _snapshot(sessionId, playing: true, commandId: transportCommandId),
    );
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  ) async {
    final started = fadeStartedFor(sessionId);
    if (!started.isCompleted) started.complete();
    await blockedFade[sessionId];
    return NativeSuccess(_snapshot(sessionId));
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) async {
    paused.add(sessionId);
    lastPauseCommandId = transportCommandId;
    return NativeSuccess(
      _snapshot(
        sessionId,
        commandId: transportCommandId,
        processingState: 'idle',
      ),
    );
  }

  @override
  Future<NativeResult<void>> pauseAll() async {
    await blockedPauseAll;
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<void>> clearAll() async {
    await blockedClearAll;
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> updateQueue(
    String sessionId, {
    required List<Map<String, Object?>> queue,
    int? queueStartIndex,
    int queueRevision = 0,
    bool repeatOne = false,
    bool repeatAll = false,
    bool shuffle = false,
  }) async {
    queueUpdates.add(sessionId);
    lastQueueRevision = queueRevision;
    return NativeSuccess(_snapshot(sessionId, playing: true));
  }

  @override
  Future<NativeResult<void>> updateArtwork(
    String sessionId, {
    required String path,
    Uri? artUri,
  }) async {
    artworkUpdates.add((sessionId: sessionId, path: path, artUri: artUri));
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setRepeatOne(
    String sessionId,
    bool repeatOne, {
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
  }) async {
    repeatUpdates++;
    return NativeSuccess(_snapshot(sessionId));
  }

  NativePlaybackSnapshot _snapshot(
    String id, {
    bool playing = false,
    int? commandId,
    String processingState = 'ready',
  }) => NativePlaybackSnapshot(
    sessionId: id,
    path: _paths[id],
    playing: playing,
    playWhenReady: playing,
    processingState: processingState,
    position: Duration.zero,
    bufferedPosition: Duration.zero,
    volume: 1,
    boostGain: 1,
    channelSwapEnabled: false,
    transportCommandId: commandId,
    stopAfterCurrentTrack: trackStops[id] ?? false,
  );
}
