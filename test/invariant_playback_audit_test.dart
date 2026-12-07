import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_queue_resolver.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/timer_runtime_calculator.dart';
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

PlaybackSession _session({String id = 'invariant-audit'}) => PlaybackSession(
  id: id,
  currentTrackPath: '/a.mp3',
  loopMode: SessionLoopMode.crossSequential,
  nonSingleLoopMode: SessionLoopMode.crossSequential,
  volume: 1,
  createdAt: DateTime(2026),
  state: const PlayerState(false, ProcessingState.idle),
);

NativePlaybackSnapshot _snapshot({
  String path = '/a.mp3',
  int command = 0,
  Duration? duration,
}) => NativePlaybackSnapshot(
  sessionId: 'invariant-audit',
  path: path,
  transportCommandId: command,
  playing: true,
  playWhenReady: true,
  processingState: 'ready',
  position: Duration.zero,
  bufferedPosition: Duration.zero,
  duration: duration,
  volume: 1,
  boostGain: 1,
  channelSwapEnabled: false,
);

MusicTrack _track(String path) => MusicTrack(
  path: path,
  displayName: path,
  groupKey: 'group',
  groupTitle: 'Group',
  groupSubtitle: '',
  isSingle: false,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'automatic track transition clears old duration before persistence',
    () async {
      final repository = _CaptureRepository();
      final playback = PlaybackFacade.create(databaseRepository: repository);
      addTearDown(playback.dispose);
      final session = _session();
      playback.registerSession(session);
      playback.applyNativeSnapshot(
        _snapshot(duration: const Duration(seconds: 120)),
        hasLibraryTrack: (_) => false,
      );
      playback.applyNativeSnapshot(
        _snapshot(path: '/b.mp3'),
        hasLibraryTrack: (_) => false,
      );
      expect(session.currentTrackPath, '/b.mp3');
      expect(session.duration, isNull);
      await playback.savePersistedState();
      expect(repository.saved!.trackPath, '/b.mp3');
      expect(repository.saved!.durationMs, 0);
    },
  );

  test('shuffle leaves the current occurrence after exhausting retries', () {
    final scope = PlaybackQueueScope(
      paths: ['/a.mp3', '/b.mp3'],
      currentIndex: 0,
      isPlaybackQueue: false,
      isCustomQueue: false,
    );
    var draws = 0;
    final next = const PlaybackQueueResolver().resolveAdvance(
      scope: scope,
      forward: true,
      loopMode: SessionLoopMode.crossRandom,
      nextInt: (_) {
        draws++;
        return 0;
      },
    );
    expect(draws, 11);
    expect(next!.path, '/b.mp3');
  });

  test('countdown rounds positive submillisecond remainders up', () {
    final now = DateTime(2026);
    for (final microseconds in [1, 999, 1000001]) {
      final tick = const TimerRuntimeCalculator().countdownTick(
        active: true,
        endsAt: now.add(Duration(microseconds: microseconds)),
        now: now,
        currentRemaining: const Duration(seconds: 1),
      );
      expect(tick.expired, isFalse);
      expect(tick.remaining, Duration(seconds: microseconds > 1000000 ? 2 : 1));
    }
  });

  test('unknown duration for the same track retains known duration', () {
    final session = _session();
    addTearDown(session.shutdown);
    session.applyNativeSnapshot(
      _snapshot(duration: const Duration(seconds: 120)),
    );
    session.applyNativeSnapshot(_snapshot());
    expect(session.duration, const Duration(seconds: 120));
  });

  for (final change in ['remove', 'restart', 'replace']) {
    testWidgets(
      'timer expiry excludes a $change during another session pause',
      (tester) async {
        final first = _session(id: 'first')..setOptimisticState(playing: true);
        final second = _session(id: 'second')
          ..setOptimisticState(playing: true);
        final sessions = [first, second];
        addTearDown(first.shutdown);
        addTearDown(second.shutdown);
        final service = TimerService();
        final timer = TimerFacade.create(
          service: service,
          powerPlatformService: PowerPlatformService(isAndroidOverride: false),
        );
        var disposed = false;
        addTearDown(() async {
          if (!disposed) await timer.dispose();
        });
        final secondPause = Completer<bool>();
        var secondPauseStarted = false;
        timer.attachRuntime(
          hasPlayingSession: () => sessions.any((s) => s.effectivePlaying),
          sessions: () => sessions,
          pauseSession: (session) async {
            session.confirmPaused();
            if (session == second) {
              secondPauseStarted = true;
              return secondPause.future;
            }
            return true;
          },
          activateAudioSession: () async => true,
          resumeSession: (_) async => false,
          onStateChanged: () {},
          onRuntimeRestored: () {},
          applyFadeMultiplier: (_) {},
        );
        timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
        timer.setAutoResume(true, 7, 0);
        timer.startCountdown();
        await tester.pump();
        service.timerEndsAt = DateTime.now();
        await tester.pump(const Duration(seconds: 1));
        expect(secondPauseStarted, isTrue);
        if (change == 'restart') {
          first.setOptimisticState(playing: true);
        } else {
          sessions.remove(first);
          if (change == 'replace') {
            final replacement = _session(id: first.id);
            addTearDown(replacement.shutdown);
            sessions.add(replacement);
          }
        }
        await timer.clearTimerPauseForManualStop(first.id);
        secondPause.complete(true);
        await tester.pump();
        expect(service.pausedByTimerSessionIds, ['second']);
        expect(service.autoResumeAt, isNotNull);
        await timer.dispose();
        disposed = true;
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );
  }

  testWidgets(
    'timer disposal invalidates an in-flight expiry',
    (tester) async {
      final session = _session()..setOptimisticState(playing: true);
      addTearDown(session.shutdown);
      final service = TimerService();
      final timer = TimerFacade.create(
        service: service,
        powerPlatformService: PowerPlatformService(isAndroidOverride: false),
      );
      final pause = Completer<bool>();
      var pauseStarted = false;
      var changes = 0;
      timer.attachRuntime(
        hasPlayingSession: () => session.effectivePlaying,
        sessions: () => [session],
        pauseSession: (_) {
          pauseStarted = true;
          return pause.future;
        },
        activateAudioSession: () async => true,
        resumeSession: (_) async => false,
        onStateChanged: () => changes++,
        onRuntimeRestored: () {},
        applyFadeMultiplier: (_) {},
      );
      timer.configureTimer(TimerMode.manual, const Duration(minutes: 5));
      timer.startCountdown();
      await tester.pump();
      service.timerEndsAt = DateTime.now();
      await tester.pump(const Duration(seconds: 1));
      expect(pauseStarted, isTrue);
      await timer.dispose();
      final changesAtDisposal = changes;
      pause.complete(true);
      await tester.pump();
      expect(changes, changesAtDisposal);
      expect(service.pausedByTimerSessionIds, isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  test(
    'bounded check: queue lookup agrees with flattening including empties',
    () {
      for (var code = 0; code < 256; code++) {
        var digits = code;
        final entries = <PlaybackQueueEntry>[];
        for (var e = 0; e < 4; e++) {
          final count = digits % 4;
          digits ~/= 4;
          entries.add(
            PlaybackQueueEntry(
              id: '$e',
              kind: PlaybackQueueEntryKind.work,
              title: '$e',
              tracks: [for (var t = 0; t < count; t++) _track('/$e/$t.mp3')],
            ),
          );
        }
        final queue = PlaybackQueueDefinition(name: 'audit', entries: entries);
        final flat = entries.expand((entry) => entry.tracks).toList();
        expect(queue.trackCount, flat.length);
        expect(queue.expandedTracks, flat);
        expect(queue.trackAt(-1), isNull);
        expect(queue.trackAt(flat.length), isNull);
        for (var i = 0; i < flat.length; i++) {
          expect(queue.trackAt(i), same(flat[i]));
          final location = queue.locationAt(i)!;
          expect(location.entry.tracks[location.offset], same(flat[i]));
        }
      }
    },
  );

  test(
    'bounded check: transport ids never decrease and stale paths cannot win',
    () {
      for (var command = 0; command < 5; command++) {
        for (var snapshot = 0; snapshot < 5; snapshot++) {
          final session = _session();
          addTearDown(session.shutdown);
          session.beginTransportCommand(commandId: command, playing: true);
          final accepted = session.applyNativeSnapshot(
            _snapshot(path: '/b.mp3', command: snapshot),
          );
          expect(accepted, snapshot >= command);
          expect(
            session.transportCommandId,
            snapshot >= command ? snapshot : command,
          );
          expect(
            session.currentTrackPath,
            snapshot >= command ? '/b.mp3' : '/a.mp3',
          );
        }
      }
    },
  );

  test('generation check: old preparation cannot finish newer preparation', () {
    final session = _session();
    addTearDown(session.shutdown);
    final old = session.beginPreparation(showLoading: true, autoPlay: true);
    final current = session.beginPreparation(showLoading: true, autoPlay: true);
    session.markNativePreparation(current.generation, '/b.mp3');
    expect(
      session.finishPreparation(
        old.generation,
        prepared: false,
        autoPlay: true,
        error: 'stale',
      ),
      isFalse,
    );
    expect(session.pendingNativeTrackPath, '/b.mp3');
    expect(session.isLoading, isTrue);
    expect(session.playbackError, isNull);
  });

  test('snapshot check: queue structure cannot be changed through aliases', () {
    final source = [_track('/a.mp3')];
    final entry = PlaybackQueueEntry(
      id: 'entry',
      kind: PlaybackQueueEntryKind.work,
      title: '',
      tracks: source,
    );
    final entries = [entry];
    final queue = PlaybackQueueDefinition(name: '', entries: entries);
    source.clear();
    entries.clear();
    expect(queue.trackCount, 1);
    expect(() => queue.entries.clear(), throwsUnsupportedError);
    expect(() => entry.tracks.clear(), throwsUnsupportedError);
  });
}

class _CaptureRepository implements PlaybackPersistenceRepository {
  PersistedPlaybackSession? saved;

  @override
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  }) async {
    saved = session;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
