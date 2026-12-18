import 'dart:async';

import 'package:doujin_audio/core/logging/app_log_service.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/player/application/listening_activity_service.dart';
import 'package:doujin_audio/features/player/domain/listening_activity.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/test_persistence_repository.dart';

void main() {
  AppRuntimeTestFixture.initialize();
  setUp(() {
    mockMethodChannel(nativePlaybackChannel, (call) async {
      if (call.method == 'setPlaybackBehavior') return {'ok': true};
      throw MissingPluginException();
    });
  });
  test(
    'restores a catalog session before the full library is available',
    () async {
      final db = await AppRuntimeTestFixture.installSharedDatabase();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        nativePlaybackChannel,
        (_) async => <String, Object?>{'ok': true},
      );
      final repository = _GatedCatalogRepository();
      final graph = createTestRuntimeGraph(
        persistenceRepository: repository,
        skipPersistence: false,
      );
      const trackPath = '/media/restore.mp3';
      final track = MusicTrack(
        path: trackPath,
        displayName: 'Restore',
        groupKey: '/media',
        groupTitle: 'Media',
        groupSubtitle: '',
        isSingle: true,
      );
      Future<void>? startup;
      try {
        await repository.upsertTracks([track]);
        await repository.seedSessions([
          PersistedPlaybackSession(
            id: 'catalog-session',
            trackPath: trackPath,
            loopModeIndex: 0,
            volume: 1,
            positionMs: 1500,
            durationMs: 8000,
            customQueueTracks: null,
            channelSwapEnabled: false,
            sortOrder: 0,
          ),
        ]);
        final restored = graph.playback.catalogStates.firstWhere(
          (state) =>
              state.sessions.any((session) => session.id == 'catalog-session'),
        );
        startup = graph.runtime.start();
        await restored.timeout(const Duration(seconds: 5));
        expect(repository.requested, {trackPath});
        expect(graph.library.library, isEmpty);
        expect(
          graph.playback.sessions['catalog-session']!.currentTrackPath,
          trackPath,
        );
        repository.catalogGate.complete();
        await startup;
        expect(graph.library.library.single.path, trackPath);
      } finally {
        if (!repository.catalogGate.isCompleted) {
          repository.catalogGate.complete();
        }
        try {
          await startup;
        } finally {
          try {
            await graph.runtime.dispose();
          } finally {
            messenger.setMockMethodCallHandler(nativePlaybackChannel, null);
            await AppRuntimeTestFixture.disposeSharedDatabase(db);
          }
        }
      }
    },
  );
  test(
    'controlled startup comparison excludes statistics from core readiness',
    () async {
      const delay = Duration(milliseconds: 200);
      final tracks = AppLogService.measureSync(
        'controlled_startup_dataset',
        () => List.generate(
          1000,
          (i) => MusicTrack(
            path: 'E:/benchmark/work-${i ~/ 10}/track-$i.mp3',
            displayName: 'Track $i',
            groupKey: 'work-${i ~/ 10}',
            groupTitle: 'Work ${i ~/ 10}',
            groupSubtitle: '',
            isSingle: false,
          ),
        ),
        details: {'tracks': 1000},
      );
      final timings = <String, int>{};
      for (final legacyOrder in [true, false]) {
        final label = legacyOrder
            ? 'legacy_dependency_order'
            : 'deferred_statistics';
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        final repository = TestPersistenceRepository();
        final statisticsStarted = Completer<void>();
        final statisticsGate = Completer<void>();
        var reads = 0;
        final activity = ListeningActivityService(
          repository: _EmptyListeningRepository(),
          readUsage: () async {
            if (++reads == 1) {
              statisticsStarted.complete();
              await Future<void>.delayed(delay);
              await statisticsGate.future;
            }
            return [];
          },
          acknowledgeUsage: (_) async {},
          resolveTrack: (_) => null,
          recordInterests:
              ({required batchId, required contributions}) async {},
        );
        final graph = createTestRuntimeGraph(
          persistenceRepository: repository,
          listeningActivity: activity,
          skipPersistence: false,
        );
        Future<void>? secondary;
        Future<void>? ready;
        try {
          await repository.upsertTracks(tracks);
          var coreReady = false;
          final stopwatch = Stopwatch()..start();
          // Current code in both runs; only the former dependency order is simulated.
          ready = AppLogService.measureAsync(
            'controlled_startup_$label',
            () async {
              await graph.runtime.start();
              if (legacyOrder) await activity.start();
              stopwatch.stop();
              timings[label] = stopwatch.elapsedMicroseconds;
              coreReady = true;
            },
            details: {
              'tracks': tracks.length,
              'statisticsDelayMs': delay.inMilliseconds,
            },
          );
          if (legacyOrder) {
            await Future.any([statisticsStarted.future, ready]);
            expect(coreReady, isFalse);
          } else {
            await ready;
            expect(reads, 0);
            secondary = graph.runtime.initializeSecondaryData();
            await statisticsStarted.future;
            expect(coreReady, isTrue);
          }
          expect(graph.persistence.hasLoadedState, isTrue);
          expect(graph.library.library.length, tracks.length);
          expect(statisticsGate.isCompleted, isFalse);
          statisticsGate.complete();
          await ready;
          await secondary;
        } finally {
          if (!statisticsGate.isCompleted) statisticsGate.complete();
          try {
            await ready;
            await secondary;
          } finally {
            try {
              await graph.runtime.dispose();
            } finally {
              await AppRuntimeTestFixture.disposeSharedDatabase(database);
            }
          }
        }
      }
      debugPrint(
        'Controlled dependency-order comparison: tracks=${tracks.length} '
        'firstStatisticsReadMs=${delay.inMilliseconds} coreReadyUs=$timings. '
        'Current code in both runs; no historical binary or device measurement.',
      );
    },
  );
}

class _GatedCatalogRepository extends TestPersistenceRepository {
  final catalogGate = Completer<void>();
  Set<String>? requested;

  @override
  Future<List<MusicTrack>> loadStartupTracks() async {
    await catalogGate.future;
    return super.loadStartupTracks();
  }

  @override
  Future<List<MusicTrack>> loadStartupTracksByPath(Set<String> paths) {
    requested = paths;
    return super.loadStartupTracksByPath(paths);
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
