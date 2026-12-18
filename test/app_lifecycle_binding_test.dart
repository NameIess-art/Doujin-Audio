import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/app/application/app_lifecycle_binding.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:doujin_audio/features/player/application/listening_activity_service.dart';
import 'package:doujin_audio/features/player/domain/listening_activity.dart';
import 'package:doujin_audio/features/player/domain/playback_usage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/test_persistence_repository.dart';
import 'support/test_playback_commands.dart';

void main() {
  AppRuntimeTestFixture.initialize();
  setUp(() {
    mockMethodChannel(nativePlaybackChannel, (call) async {
      if (call.method == 'setPlaybackBehavior') return {'ok': true};
      throw MissingPluginException();
    });
  });

  for (final (platform, isTemporary) in [
    (TargetPlatform.android, false),
    (TargetPlatform.android, true),
    (TargetPlatform.windows, true),
  ]) {
    test(
      '$platform persists resume targets (temporary=$isTemporary)',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        addTearDown(
          () => AppRuntimeTestFixture.disposeSharedDatabase(database),
        );
        final repository = TestPersistenceRepository();
        final graph = createTestRuntimeGraph(
          persistenceRepository: repository,
          skipPersistence: false,
        );
        addTearDown(graph.runtime.dispose);
        await graph.runtime.start();

        final directory = await createTempTestDir('resume_batch');
        final media = await File.fromUri(
          directory.uri.resolve('background.mp3'),
        ).create();
        final track = MusicTrack(
          path: media.path,
          displayName: 'Background',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final session =
            graph.playback.createTrackSession(
              track,
              customQueueTracks: [track],
              isTemporary: isTemporary,
            )..setOptimisticState(
              playing: true,
              processingState: ProcessingState.ready,
            );
        session.setOptimisticPosition(const Duration(seconds: 14));
        graph.playback.publishSessionState(session.id);

        if (platform == TargetPlatform.android) {
          // Android may remove the task before Dart disposal runs.
          await graph.runtime.enterBackground();
          expect(session.playbackRequested, isTrue);
        } else {
          await graph.runtime.dispose();
        }

        final restarted = PlaybackFacade.create(databaseRepository: repository);
        addTearDown(restarted.dispose);
        await restarted.loadPersistedState();
        expect(restarted.hasActivePlayback, isFalse);
        expect(
          restarted.sessions[session.id]?.position,
          const Duration(seconds: 14),
        );
        expect(restarted.sessions[session.id]?.isTemporary, isTemporary);
        expect(restarted.canResumeLastPlayback, isTrue);

        restarted.attachPlaybackCommands(
          prepareSession:
              (
                session, {
                required nextPath,
                autoPlay = true,
                forceStartAtZero = false,
                showLoading = true,
                targetQueueIndex,
              }) async {
                expect(nextPath, track.path);
                expect(session.position, const Duration(seconds: 14));
                expect(autoPlay, isTrue);
                expect(forceStartAtZero, isFalse);
                session.setOptimisticState(playing: true);
                return true;
              },
          pauseSession: (_) async => fail('Resume must not pause playback'),
          startSession: (_, {required shouldStartTriggerCountdown}) async =>
              fail('A cold session must prepare its source first'),
          resolveAdvance: (_, {required forward}) => null,
          hasAdjacent: (_, {required forward}) => false,
        );
        expect(await restarted.resumeLastPlayback(), isTrue);
        expect(restarted.hasActivePlayback, isTrue);
      },
    );
  }

  test(
    'foreground resume removes a temporary session deleted on disk',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final database = await AppRuntimeTestFixture.installSharedDatabase();
      addTearDown(() => AppRuntimeTestFixture.disposeSharedDatabase(database));
      final directory = await createTempTestDir('resume_cleanup');
      final media = await File.fromUri(
        directory.uri.resolve('deleted.mp3'),
      ).create();
      final repository = TestPersistenceRepository();
      final graph = createTestRuntimeGraph(
        persistenceRepository: repository,
        skipPersistence: false,
      );
      addTearDown(graph.runtime.dispose);
      await graph.runtime.start();
      final track = MusicTrack(
        path: media.path,
        displayName: 'Deleted',
        groupKey: directory.path,
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );
      final session = graph.playback.createTrackSession(
        track,
        customQueueTracks: [track],
        isTemporary: true,
      );
      await graph.runtime.enterBackground();
      expect((await repository.loadAllSessions()).map((item) => item.id), [
        session.id,
      ]);

      await media.delete();
      await graph.runtime.resumeForeground();
      expect(graph.playback.sessions, isEmpty);
      expect(await repository.loadAllSessions(), isEmpty);
    },
  );

  for (final completed in [false, true]) {
    test(
      'Android updates the background resume target (completed=$completed)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          nativePlaybackChannel,
          (_) async => <String, Object?>{'ok': true},
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(nativePlaybackChannel, null),
        );
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        addTearDown(
          () => AppRuntimeTestFixture.disposeSharedDatabase(database),
        );
        final repository = TestPersistenceRepository();
        final graph = createTestRuntimeGraph(
          persistenceRepository: repository,
          skipPersistence: false,
        );
        addTearDown(graph.runtime.dispose);
        await graph.runtime.start();
        final directory = await createTempTestDir('background_resume');
        final tracks = [
          for (final name in ['first', 'second'])
            testMusicTrack(
              name: name,
              path: (await File.fromUri(
                directory.uri.resolve('$name.mp3'),
              ).create()).path,
              groupKey: directory.path,
              groupTitle: 'Music',
            ),
        ];
        final session =
            graph.playback.createTrackSession(
              tracks.first,
              customQueueTracks: tracks,
              isTemporary: true,
              loopMode: SessionLoopMode.folderOnce,
            )..setOptimisticState(
              playing: true,
              processingState: ProcessingState.ready,
            );
        await graph.runtime.enterBackground();

        final index = completed ? 0 : 1;
        graph.playbackCommands.handleNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: tracks[index].path,
            queueIndex: index,
            playing: !completed,
            playWhenReady: !completed,
            processingState: completed ? 'completed' : 'ready',
            position: const Duration(seconds: 18),
            bufferedPosition: const Duration(seconds: 18),
            volume: 1,
            boostGain: 1,
            channelSwapEnabled: false,
          ),
        );
        await graph.playback.flushSessionStatePersistence();

        final restarted = PlaybackFacade.create(databaseRepository: repository);
        addTearDown(restarted.dispose);
        await restarted.loadPersistedState();
        expect(
          restarted.sessions[session.id]?.currentTrackPath,
          tracks[index].path,
        );
        expect(
          restarted.sessions[session.id]?.position,
          const Duration(seconds: 18),
        );
        expect(restarted.canResumeLastPlayback, !completed);
      },
    );
  }

  test(
    'core readiness excludes secondary hydration and merges requests',
    () async {
      final online = Completer<void>();
      final history = Completer<void>();
      final started = Completer<void>();
      var onlineStarts = 0;
      var historyStarts = 0;
      var disposals = 0;
      final graph = createTestRuntimeGraph(
        initializeSecondaryData: () {
          onlineStarts++;
          started.complete();
          return online.future;
        },
        initializeListeningHistory: () {
          historyStarts++;
          return history.future;
        },
        disposeSecondaryData: () => disposals++,
      );
      addTearDown(graph.runtime.dispose);
      final secondary = graph.runtime.initializeSecondaryData();
      expect(graph.runtime.initializeSecondaryData(), same(secondary));
      await graph.runtime.start();
      await started.future;
      expect(graph.persistence.hasLoadedState, isTrue);
      expect(online.isCompleted, isFalse);
      expect(history.isCompleted, isFalse);
      online.complete();
      history.complete();
      await secondary;
      await graph.runtime.initializeSecondaryData();
      expect(onlineStarts, 1);
      expect(historyStarts, 1);
      await graph.runtime.dispose();
      expect(disposals, 1);
    },
  );

  test('shutdown drains secondary work before releasing its owners', () async {
    final pending = Completer<void>();
    final started = Completer<void>();
    var released = false;
    final graph = createTestRuntimeGraph(
      initializeSecondaryData: () {
        started.complete();
        return pending.future;
      },
      disposeSecondaryData: () => released = true,
    );
    final secondary = graph.runtime.initializeSecondaryData();
    await started.future;
    final shutdown = graph.runtime.dispose();
    expect(graph.runtime.dispose(), same(shutdown));
    await expectLater(graph.runtime.start(), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    expect(released, isFalse);
    pending.complete();
    await secondary;
    await shutdown;
    expect(released, isTrue);
    await graph.runtime.initializeSecondaryData();
  });

  test(
    'shutdown before secondary dispatch prevents all secondary work',
    () async {
      var starts = 0;
      final graph = createTestRuntimeGraph(
        initializeSecondaryData: () async => starts++,
        initializeListeningHistory: () async => starts++,
      );
      final secondary = graph.runtime.initializeSecondaryData();
      await graph.runtime.dispose();
      await secondary;
      expect(starts, 0);
    },
  );

  test(
    'secondary failure leaves core ready and successful history reusable',
    () async {
      var attempts = 0;
      var historyStarts = 0;
      final graph = createTestRuntimeGraph(
        initializeSecondaryData: () async {
          if (++attempts == 1) throw StateError('online restore failed');
        },
        initializeListeningHistory: () async => historyStarts++,
      );
      addTearDown(graph.runtime.dispose);
      await expectLater(
        graph.runtime.initializeSecondaryData(),
        throwsStateError,
      );
      expect(graph.persistence.hasLoadedState, isTrue);
      expect(historyStarts, 1);
      await graph.runtime.initializeSecondaryData();
      expect(attempts, 2);
      expect(historyStarts, 1);
    },
  );

  test(
    'foreground restoration completes while statistics import is pending',
    () async {
      final pending = Completer<void>();
      final importing = Completer<void>();
      var reads = 0;
      final activity = ListeningActivityService(
        repository: _EmptyListeningRepository(),
        readUsage: () async {
          if (++reads == 2) {
            importing.complete();
            await pending.future;
          }
          return [];
        },
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final graph = createTestRuntimeGraph(listeningActivity: activity);
      await graph.runtime.initializeSecondaryData();
      final resume = graph.runtime.resumeForeground();
      await importing.future;
      await resume;
      expect(pending.isCompleted, isFalse);
      var closed = false;
      final shutdown = graph.runtime.dispose().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      pending.complete();
      await shutdown;
      final finalReads = reads;
      await activity.refresh();
      await activity.start();
      expect(reads, finalReads);
    },
  );

  test(
    'lifecycle retains unchanged statistics and reloads imported usage or a new day',
    () async {
      final repository = _CountingListeningRepository();
      var pending = <PlaybackUsageBatch>[];
      var now = DateTime(2026, 11, 2, 23, 50);
      final acknowledged = <String>[];
      final activity = ListeningActivityService(
        repository: repository,
        readUsage: () async => pending,
        acknowledgeUsage: (ids) async {
          acknowledged.addAll(ids);
          pending = [];
        },
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
        now: () => now,
      );
      final graph = createTestRuntimeGraph(listeningActivity: activity);
      addTearDown(graph.runtime.dispose);
      await graph.runtime.initializeSecondaryData();
      final initial = await activity.states.first;
      expect(repository.dayReads, 1);
      expect(repository.historyReads, 1);

      await graph.runtime.enterBackground();
      await graph.runtime.resumeForeground();
      // Lifecycle imports are intentionally asynchronous; serialize behind them.
      await activity.refresh(forceReload: false);
      expect(await activity.states.first, same(initial));
      expect(repository.dayReads, 1);
      expect(repository.historyReads, 1);

      pending = [const PlaybackUsageBatch(id: 'background-usage', days: [])];
      await graph.runtime.resumeForeground();
      await activity.refresh(forceReload: false);
      final imported = await activity.states.first;
      expect(imported, isNot(same(initial)));
      expect(acknowledged, ['background-usage']);
      expect(repository.dayReads, 2);
      expect(repository.historyReads, 2);

      now = DateTime(2026, 11, 3);
      await graph.runtime.resumeForeground();
      await activity.refresh(forceReload: false);
      expect(await activity.states.first, isNot(same(imported)));
      expect(repository.dayReads, 3);
      expect(repository.historyReads, 3);
    },
  );

  test(
    'failed history migration still starts imports and retries on resume',
    () async {
      var migrations = 0;
      var imports = 0;
      final retried = Completer<void>();
      final activity = ListeningActivityService(
        repository: _EmptyListeningRepository(),
        readUsage: () async {
          imports++;
          return [];
        },
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final graph = createTestRuntimeGraph(
        listeningActivity: activity,
        initializeListeningHistory: () async {
          if (++migrations == 1) throw StateError('history unavailable');
          retried.complete();
        },
      );
      addTearDown(graph.runtime.dispose);
      await expectLater(
        graph.runtime.initializeSecondaryData(),
        throwsStateError,
      );
      expect(imports, 1);
      await graph.runtime.resumeForeground();
      await retried.future;
      expect(migrations, 2);
    },
  );

  test(
    'fastShutdown skips pending secondary work and listening refresh',
    () async {
      final stuckSecondary = Completer<void>();
      final secondaryStarted = Completer<void>();
      var refreshReads = 0;
      var secondaryDisposed = false;
      final activity = ListeningActivityService(
        repository: _EmptyListeningRepository(),
        readUsage: () async {
          refreshReads++;
          return [];
        },
        acknowledgeUsage: (_) async {},
        resolveTrack: (_) => null,
        recordInterests: ({required batchId, required contributions}) async {},
      );
      final graph = createTestRuntimeGraph(
        listeningActivity: activity,
        initializeSecondaryData: () {
          secondaryStarted.complete();
          return stuckSecondary.future;
        },
        disposeSecondaryData: () => secondaryDisposed = true,
      );
      await graph.runtime.start();
      final secondary = graph.runtime.initializeSecondaryData();
      await secondaryStarted.future;
      final readsBeforeDispose = refreshReads;

      final lifecycle = graph.runtime as AppLifecycleBinding;
      await lifecycle.dispose(fastShutdown: true).timeout(
        const Duration(seconds: 2),
      );

      expect(secondaryDisposed, isTrue);
      expect(refreshReads, readsBeforeDispose);
      stuckSecondary.complete();
      await secondary;
    },
  );

  test(
    'enterBackground before startup completes syncs playback mode on start',
    () async {
      final graph = createTestRuntimeGraph();
      addTearDown(graph.runtime.dispose);
      expect(
        graph.playback.positionBucketSeconds,
        PlaybackFacade.foregroundPositionBucketSeconds,
      );

      await graph.runtime.enterBackground();
      await graph.runtime.start();

      expect(
        graph.playback.positionBucketSeconds,
        PlaybackFacade.backgroundPositionBucketSeconds,
      );
    },
  );

  test(
    'resumeForeground defers background sync and cancels it if backgrounded again',
    () async {
      final previousDelay = AppLifecycleBinding.resumeBackgroundSyncDelay;
      AppLifecycleBinding.resumeBackgroundSyncDelay = const Duration(
        milliseconds: 40,
      );
      addTearDown(
        () => AppLifecycleBinding.resumeBackgroundSyncDelay = previousDelay,
      );
      var syncCalls = 0;
      final graph = createTestRuntimeGraph(
        onBackgroundSync: () async => syncCalls++,
      );
      addTearDown(graph.runtime.dispose);
      await graph.runtime.start();

      await graph.runtime.resumeForeground();
      expect(syncCalls, 0);

      // Re-entering background cancels the pending resume sync and runs the
      // background sync directly once.
      await graph.runtime.enterBackground();
      expect(syncCalls, 1);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(syncCalls, 1);

      await graph.runtime.resumeForeground();
      expect(syncCalls, 1);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(syncCalls, 2);
    },
  );
}

class _CountingListeningRepository extends _EmptyListeningRepository {
  int dayReads = 0;
  int historyReads = 0;

  @override
  Future<bool> importBatch(
    String batchId,
    List<ListeningDayContribution> days,
  ) async => true;

  @override
  Future<List<ListeningDay>> loadDays() {
    dayReads++;
    return super.loadDays();
  }

  @override
  Future<List<ListeningHistoryEntry>> loadHistory({
    HistoryRange? range,
    ListeningHistoryEntry? after,
    int limit = 40,
  }) {
    historyReads++;
    return super.loadHistory(limit: limit, range: range, after: after);
  }
}

class _EmptyListeningRepository extends Fake
    implements ListeningActivityRepository {
  @override
  Future<List<ListeningDay>> loadDays() async => [];

  @override
  Future<List<ListeningHistoryEntry>> loadHistory({
    HistoryRange? range,
    ListeningHistoryEntry? after,
    int limit = 40,
  }) async => [];
}
