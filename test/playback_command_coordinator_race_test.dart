import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'support/runtime_test_models.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'support/test_persistence_repository.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/core/platform/notifications_platform_service.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/app/presentation/app_interaction_effects_controller.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/features/library/presentation/library_cover_ui_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:doujin_audio/infrastructure/sqlite/sqlite_playback_repository.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'support/app_runtime_test_fixture.dart';

class _DeferredPlaybackQueueRepository extends SqlitePlaybackRepository {
  _DeferredPlaybackQueueRepository(AppDatabase database)
    : super(database: database);

  Completer<void>? queueLoadGate;
  final queueLoadStarted = Completer<void>();

  @override
  Future<PersistedPlaybackSession?> loadSessionQueue(String sessionId) async {
    final item = await super.loadSessionQueue(sessionId);
    if (!queueLoadStarted.isCompleted) queueLoadStarted.complete();
    await queueLoadGate?.future;
    return item;
  }
}

void main() {
  AppRuntimeTestFixture.initialize();

  late AppRuntimeTestFixture fixture;
  late AppRuntimeGraph runtimeGraph;
  late Database db;

  setUp(() async {
    fixture = await AppRuntimeTestFixture.create();
    runtimeGraph = fixture.runtimeGraph;
    db = fixture.database;
  });

  tearDown(() async {
    await fixture.dispose(currentGraph: runtimeGraph);
  });

  MusicTrack queueTrack(String name, {String group = '/work'}) =>
      testMusicTrack(
        name: name,
        path: PathMatcher.normalize('$group/$name.mp3'),
        groupKey: PathMatcher.normalize(group),
        groupTitle: group,
      );

  for (final loadAlreadyStarted in [false, true]) {
    test(
      'first online play replaces a restored temporary queue (pending load: $loadAlreadyStarted)',
      () async {
        final repository = _DeferredPlaybackQueueRepository(
          AppDatabase.test(db),
        );
        final previous = queueTrack(
          'previous',
          group: 'https://example.com/previous',
        );
        await repository.upsertSession(
          PersistedPlaybackSession(
            id: 'restored-temporary',
            trackPath: previous.path,
            isTemporary: true,
            loopModeIndex: SessionLoopMode.folderSequential.index,
            volume: 1,
            positionMs: 0,
            durationMs: 0,
            customQueueTracks: [previous],
            channelSwapEnabled: false,
            sortOrder: 0,
          ),
        );
        final playback = PlaybackFacade.create(databaseRepository: repository);
        final graph = createTestRuntimeGraph(playback: playback);
        addTearDown(graph.runtime.dispose);
        final selected = queueTrack(
          'selected',
          group: 'https://example.com/new',
        );
        final nativeQueues = <List<String>>[];
        var plays = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              final args = call.arguments is Map
                  ? call.arguments as Map<Object?, Object?>
                  : const <Object?, Object?>{};
              if (call.method == NativePlaybackMethod.snapshot) {
                return {
                  'ok': true,
                  'value': {'sessions': <Object>[]},
                };
              }
              if (call.method == NativePlaybackMethod.prepareSession ||
                  call.method == NativePlaybackMethod.play) {
                final playing = call.method == NativePlaybackMethod.play;
                if (playing) {
                  plays++;
                } else {
                  nativeQueues.add([
                    for (final item in args['queue'] as List)
                      (item as Map)['path'] as String,
                  ]);
                }
                return {
                  'ok': true,
                  'value': {
                    'sessionId': args['sessionId'],
                    'path': selected.path,
                    'playing': playing,
                    'playWhenReady': playing,
                    'processingState': playing ? 'ready' : 'idle',
                    'transportCommandId': args['transportCommandId'] ?? 0,
                  },
                };
              }
              return {'ok': true, 'value': null};
            });
        await playback.loadPersistedState();
        final restored = playback.sessions.values.single;
        expect(restored.queueLoadingRequired, isTrue);
        expect(restored.customQueueTracks, isNull);

        Future<bool>? previousLoad;
        if (loadAlreadyStarted) {
          repository.queueLoadGate = Completer<void>();
          previousLoad = playback.ensureSessionQueueLoaded(restored.id);
          await repository.queueLoadStarted.future;
        }

        try {
          expect(await playback.playDirect(Future.value([selected])), isTrue);
          expect(nativeQueues, [
            [selected.path],
          ]);
          expect(plays, 1);
          expect(restored.queueLoadingRequired, isFalse);
          expect(restored.persistedCurrentTrack, isNull);
        } finally {
          repository.queueLoadGate?.complete();
          if (previousLoad != null) expect(await previousLoad, isTrue);
        }
        expect(restored.customQueueTracks, [selected]);
        expect(restored.state.playing, isTrue);
      },
    );
  }

  test('a cold session clears stored duration when starting another track',
      () async {
    final first = queueTrack('first');
    final next = queueTrack('next');
    final session = PlaybackSession(
      id: 'cold-track-switch',
      currentTrackPath: first.path,
      loopMode: SessionLoopMode.folderSequential,
      nonSingleLoopMode: SessionLoopMode.folderSequential,
      volume: 1,
      createdAt: DateTime(2026),
      state: const PlayerState(false, ProcessingState.idle),
      customQueueTracks: [first, next],
    )..setOptimisticDuration(const Duration(minutes: 2));
    runtimeGraph.playback.registerSession(session);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
          if (call.method != NativePlaybackMethod.prepareSession &&
              call.method != NativePlaybackMethod.play) {
            return {'ok': true, 'value': null};
          }
          final args = call.arguments as Map<Object?, Object?>;
          final playing = call.method == NativePlaybackMethod.play;
          return {
            'ok': true,
            'value': {
              'sessionId': session.id,
              'path': next.path,
              'playing': playing,
              'playWhenReady': playing,
              'processingState': 'ready',
              'positionMs': 0,
              'bufferedPositionMs': 0,
              'transportCommandId': args['transportCommandId'],
            },
          };
        });
    expect(session.loadedPath, isNull);
    expect(
      await runtimeGraph.playbackCommands.prepareAndPlay(
        session,
        nextPath: next.path,
      ),
      isTrue,
    );
    expect(session.currentTrackPath, next.path);
    expect(session.duration, isNull);
  });

  for (final failUpdate in [false, true]) {
    test(
      'direct playback synchronizes the same source queue (retry: $failUpdate)',
      () async {
        final playback = runtimeGraph.playback;
        var nativeQueue = <Map<Object?, Object?>>[];
        var nativeIndex = 0;
        var preparations = 0;
        var queueUpdates = 0;
        var failNextUpdate = failUpdate;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (
              MethodCall call,
            ) async {
              final args = call.arguments is Map
                  ? call.arguments as Map<Object?, Object?>
                  : const <Object?, Object?>{};
              if (call.method == NativePlaybackMethod.prepareSession ||
                  call.method == NativePlaybackMethod.updateQueue) {
                if (call.method == NativePlaybackMethod.prepareSession) {
                  preparations++;
                } else {
                  queueUpdates++;
                  if (failNextUpdate) {
                    failNextUpdate = false;
                    return {
                      'ok': false,
                      'error': 'Injected queue update failure',
                      'errorCode': 'player_error',
                    };
                  }
                }
                nativeQueue = (args['queue'] as List)
                    .cast<Map<Object?, Object?>>();
                nativeIndex = args['queueStartIndex'] as int? ?? 0;
              }
              if (call.method == NativePlaybackMethod.play ||
                  call.method == NativePlaybackMethod.prepareSession) {
                final current = nativeQueue[nativeIndex];
                final playing = call.method == NativePlaybackMethod.play;
                return {
                  'ok': true,
                  'value': {
                    'sessionId': args['sessionId'],
                    'path': current['path'],
                    'uri': current['uri'],
                    'playing': playing,
                    'playWhenReady': playing,
                    'processingState': 'ready',
                    'positionMs': 7000,
                    'queueIndex': nativeIndex,
                    'transportCommandId': args['transportCommandId'],
                  },
                };
              }
              return {'ok': true, 'value': null};
            });
        final a = queueTrack('a');
        final b = queueTrack('b');
        final c = queueTrack('c');
        expect(await playback.playDirect([a, b]), isTrue);
        final first = playback.sessions.values.single;
        expect(first.state.processingState, ProcessingState.ready);
        expect(first.loadedPath, PathMatcher.normalize(a.path));
        expect(first.currentTrackPath, a.path);
        expect(
          nativeQueue.map(
            (item) => PathMatcher.normalize(item['path'] as String),
          ),
          [a.path, b.path].map(PathMatcher.normalize),
        );
        if (failUpdate) {
          expect(await playback.playDirect([a, c]), isFalse);
          expect(nativeQueue.last['path'], b.path);
          expect(first.playbackError, isNotNull);
          await playback.toggleSessionPlayPause(first.id);
          expect(nativeQueue.last['path'], c.path);
          expect(first.playbackError, isNull);
        }
        expect(await playback.playDirect([a, c]), isTrue);
        expect(
          playback.sessions.values.single.customQueueTracks!.map((t) => t.path),
          [a.path, c.path],
        );
        expect(
          nativeQueue.map(
            (item) => PathMatcher.normalize(item['path'] as String),
          ),
          [a.path, c.path].map(PathMatcher.normalize),
          reason:
              'Native queue must match UI; prepares=$preparations, updates=$queueUpdates',
        );
        expect(await playback.playDirect([a]), isTrue);
        expect(nativeQueue.map((item) => item['path']), [a.path]);
        expect(preparations, 1);
        expect(queueUpdates, failUpdate ? 4 : 2);
        expect(first.position, const Duration(seconds: 7));
      },
    );
  }

  for (final scenario in ['scoped index', 'cached path']) {
    test('failed seek corrects actual position with $scenario', () async {
      final playback = runtimeGraph.playback;
      final current = scenario == 'cached path'
          ? testMusicTrack(
              name: 'current',
              path: 'https://example.com/current.mp3',
              groupKey: 'remote',
              groupTitle: 'Remote',
            )
          : queueTrack('current');
      final session =
          playback.createTrackSession(
              current,
              customQueueTracks: scenario == 'scoped index'
                  ? [queueTrack('other', group: '/another'), current]
                  : [current],
            )
            ..loadedPath = current.path
            ..lastKnownPosition = const Duration(seconds: 7);
      if (scenario == 'scoped index') session.currentQueueIndex = 1;
      final nativePath = scenario == 'cached path'
          ? 'C:/cache/current.mp3'
          : current.path;
      if (scenario == 'cached path') {
        playback.rememberRetargetedPath(current.path, nativePath);
      }
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.seek) {
              return {
                'ok': false,
                'error': 'Injected seek failure',
                'code': 'player_error',
              };
            }
            if (call.method == NativePlaybackMethod.snapshot) {
              return {
                'ok': true,
                'value': {
                  'sessions': [
                    {
                      'sessionId': session.id,
                      'path': nativePath,
                      'playing': false,
                      'processingState': 'ready',
                      'positionMs': 7000,
                      'queueIndex': 0,
                    },
                  ],
                },
              };
            }
            return {'ok': true, 'value': null};
          });
      await playback.seekSession(session.id, const Duration(seconds: 20));
      expect(session.position, const Duration(seconds: 7));
    });
  }

  group('playback cache leases', () {
    late Directory temporaryDirectory;
    late Directory cacheDirectory;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'playback_cache_lease_',
      );
      cacheDirectory = await Directory(
        '${temporaryDirectory.path}/asmr_playback_cache',
      ).create();
      AppCacheService.resetForTest(
        temporaryDirectories: () async => [temporaryDirectory],
      );
      AppCacheService.scheduledEnforceEnabled = false;
    });

    tearDown(() async {
      await temporaryDirectory.delete(recursive: true);
    });

    Future<(MusicTrack, File)> cachedTrack(String name) async {
      final file = await File(
        PathMatcher.normalize('${cacheDirectory.path}/$name.mp3'),
      ).writeAsBytes([1, 2, 3]);
      final track = testMusicTrack(
        name: name,
        path: 'https://example.com/audio/$name.mp3',
        groupKey: 'cached-work',
        groupTitle: 'Cached work',
        isSingle: true,
      );
      runtimeGraph.playback.rememberRetargetedPath(track.path, file.path);
      return (track, file);
    }

    Map<String, Object?> nativeSuccess(MethodCall call) {
      if (![
        NativePlaybackMethod.play,
        NativePlaybackMethod.pause,
      ].contains(call.method)) {
        return {'ok': true, 'value': null};
      }
      final arguments = call.arguments as Map<Object?, Object?>;
      final sessionId = arguments['sessionId']! as String;
      final session = runtimeGraph.playback.sessions[sessionId]!;
      final sourcePath = runtimeGraph.playback.resolveRetargetedPath(
        arguments['path'] as String? ?? session.loadedPath!,
      );
      final playing = call.method == NativePlaybackMethod.play;
      return {
        'ok': true,
        'value': {
          'sessionId': sessionId,
          'path': sourcePath,
          'uri': PathMatcher.isRemoteUri(sourcePath)
              ? sourcePath
              : Uri.file(sourcePath).toString(),
          'playing': playing,
          'playWhenReady': playing,
          'processingState': 'ready',
          'positionMs': 0,
          'bufferedPositionMs': 0,
          'volume': 1.0,
          'channelSwap': false,
          if (arguments['transportCommandId'] != null)
            'transportCommandId': arguments['transportCommandId'],
        },
      };
    }

    for (final cacheState in ['ready', 'missing', 'empty']) {
      test(
        'chapter playback validates $cacheState cache before preparing',
        () async {
          await runtimeGraph.settings.setAsmrPlaybackCacheEnabled(false);
          const stream = 'https://v.weeab0o.xyz/chapters.m3u8';
          const logicalPath = '$stream#eara-chapter=60000,90000';
          final cached = await File(
            PathMatcher.normalize('${cacheDirectory.path}/chapter.m4a'),
          ).writeAsBytes(cacheState == 'empty' ? [] : [1, 2, 3]);
          final track =
              testMusicTrack(
                name: 'Chapter',
                path: logicalPath,
                groupKey: 'chapter-work',
                groupTitle: 'Chapter work',
              ).copyWith(
                remoteMetadataKind: MusicTrack.remoteMetadataKindJapaneseAsmr,
                remoteMetadata: {
                  'playbackUrls': [logicalPath],
                },
              );
          runtimeGraph.playback.rememberRetargetedPath(track.path, cached.path);
          if (cacheState == 'missing') {
            await AppCacheService.clearTemporaryCaches();
            expect(await cached.exists(), isFalse);
          }
          Map<Object?, Object?>? prepared;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
                if (call.method == NativePlaybackMethod.prepareSession) {
                  prepared = call.arguments as Map<Object?, Object?>;
                }
                return nativeSuccess(call);
              });
          final session = runtimeGraph.playback.createTrackSession(
            track,
            customQueueTracks: [track],
          );
          expect(
            await runtimeGraph.playbackCommands.prepareSession(
              session,
              nextPath: logicalPath,
            ),
            isTrue,
          );
          final item = (prepared!['queue'] as List).single as Map;
          if (cacheState == 'ready') {
            expect(prepared!['path'], cached.path);
            expect(item['uri'], Uri.file(cached.path).toString());
            expect(item['clipStartMs'], isNull);
            expect(item['clipEndMs'], isNull);
            await AppCacheService.clearTemporaryCaches();
            expect(await cached.exists(), isTrue);
          } else {
            expect(
              runtimeGraph.playback.resolveRetargetedPath(logicalPath),
              logicalPath,
            );
            expect(prepared!['path'], logicalPath);
            expect(item['uri'], stream);
            expect(item['clipStartMs'], 60000);
            expect(item['clipEndMs'], 90000);
            expect(item['httpHeaders'], {
              'Referer': 'https://japaneseasmr.com/',
            });
          }
          expect(item['candidateUris'], [stream]);
        },
      );
    }

    test(
      'aliased cache survives preparation, pause and shared sessions',
      () async {
        final (track, cached) = await cachedTrack('shared');
        final unused = await File(
          '${cacheDirectory.path}/unused.mp3',
        ).writeAsBytes([4]);
        final started = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession &&
                  !started.isCompleted) {
                started.complete();
                await release.future;
              }
              return nativeSuccess(call);
            });
        final first = runtimeGraph.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        );
        final preparation = runtimeGraph.playbackCommands.prepareSession(
          first,
          nextPath: track.path,
          showLoading: false,
        );
        await started.future;

        expect(first.pendingNativeTrackPath, cached.path);
        await AppCacheService.clearTemporaryCaches();
        expect(await cached.exists(), isTrue);
        expect(await unused.exists(), isFalse);
        release.complete();
        expect(await preparation, isTrue);
        expect(await runtimeGraph.playbackCommands.pauseSession(first), isTrue);
        expect(
          runtimeGraph.playback.resolveRetargetedPath(first.loadedPath!),
          cached.path,
        );
        expect(first.playbackRequested, isFalse);
        await AppCacheService.clearTemporaryCaches();
        expect(await cached.exists(), isTrue);

        final second = runtimeGraph.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        );
        expect(
          await runtimeGraph.playbackCommands.prepareSession(
            second,
            nextPath: track.path,
          ),
          isTrue,
        );
        expect(
          await runtimeGraph.playbackCommands.pauseSession(second),
          isTrue,
        );
        expect(await runtimeGraph.playback.removeSession(first.id), isTrue);
        await AppCacheService.clearTemporaryCaches();
        expect(await cached.exists(), isTrue);
        expect(await runtimeGraph.playback.removeSession(second.id), isTrue);
        await AppCacheService.clearTemporaryCaches();
        expect(await cached.exists(), isFalse);
      },
    );

    test(
      'failed switch retains cache files referenced by the native queue',
      () async {
        final (oldTrack, oldCache) = await cachedTrack('old');
        final (nextTrack, nextCache) = await cachedTrack('next');
        final session = runtimeGraph.playback.createTrackSession(
          oldTrack,
          customQueueTracks: [oldTrack, nextTrack],
        );
        final started = Completer<void>();
        final release = Completer<void>();
        var failedAttempts = 0;
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession &&
                  (call.arguments as Map)['path'] == nextCache.path) {
                failedAttempts++;
                if (!started.isCompleted) started.complete();
                await release.future;
                return {'ok': false, 'error': 'Cannot prepare cached target.'};
              }
              return nativeSuccess(call);
            });
        expect(
          await runtimeGraph.playbackCommands.prepareSession(
            session,
            nextPath: oldTrack.path,
          ),
          isTrue,
        );
        expect(
          await runtimeGraph.playbackCommands.pauseSession(session),
          isTrue,
        );
        await AppCacheService.clearTemporaryCaches();
        expect(await nextCache.exists(), isTrue);
        final switching = runtimeGraph.playbackCommands.prepareSession(
          session,
          nextPath: nextTrack.path,
          showLoading: false,
        );
        await started.future;

        expect(
          runtimeGraph.playback.resolveRetargetedPath(session.loadedPath!),
          oldCache.path,
        );
        expect(session.pendingNativeTrackPath, nextCache.path);
        await AppCacheService.clearTemporaryCaches();
        expect(await oldCache.exists(), isTrue);
        expect(await nextCache.exists(), isTrue);
        release.complete();
        expect(await switching, isFalse);
        expect(failedAttempts, 2);
        expect(
          runtimeGraph.playback.resolveRetargetedPath(session.loadedPath!),
          oldCache.path,
        );
        expect(session.pendingNativeTrackPath, isNull);
        expect(session.playbackRequested, isFalse);
        await AppCacheService.clearTemporaryCaches();
        expect(await oldCache.exists(), isTrue);
        expect(await nextCache.exists(), isTrue);
        expect(await runtimeGraph.playback.removeSession(session.id), isTrue);
        await AppCacheService.clearTemporaryCaches();
        expect(await oldCache.exists(), isFalse);
        expect(await nextCache.exists(), isFalse);
      },
    );

    test('progress snapshots retain leases and queue changes refresh them', () async {
      final (track, current) = await cachedTrack('snapshot-current');
      final (_, next) = await cachedTrack('snapshot-next');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            return nativeSuccess(call);
          });
      final session = runtimeGraph.playback.createTrackSession(
        track,
        customQueueTracks: [track],
      );
      expect(await runtimeGraph.playbackCommands.prepareSession(
        session,
        nextPath: track.path,
      ), isTrue);
      void progress(int seconds) {
        runtimeGraph.playbackCommands.handleNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: current.path,
            playing: true,
            playWhenReady: true,
            processingState: 'ready',
            position: Duration(seconds: seconds),
            bufferedPosition: Duration(seconds: seconds + 1),
            volume: 1,
            boostGain: 1,
            channelSwapEnabled: false,
          ),
        );
      }
      session.nativePlaybackQueueCache = [
        ...session.nativePlaybackQueueCache!,
        {'path': next.path},
      ];
      progress(1);
      progress(2);
      await AppCacheService.clearTemporaryCaches();
      expect(await current.exists(), isTrue);
      expect(await next.exists(), isTrue);
      session.nativePlaybackQueueCache = [session.nativePlaybackQueueCache!.first];
      progress(3);
      await AppCacheService.clearTemporaryCaches();
      expect(await current.exists(), isTrue);
      expect(await next.exists(), isFalse);
    });

    test('failed cold preparation releases its pending cache lease', () async {
      final (track, cached) = await cachedTrack('failed');
      final session = runtimeGraph.playback.createTrackSession(
        track,
        customQueueTracks: [track],
      );
      final started = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) {
              if (!started.isCompleted) started.complete();
              await release.future;
              return {'ok': false, 'error': 'Cannot prepare cached source.'};
            }
            return nativeSuccess(call);
          });
      final preparation = runtimeGraph.playbackCommands.prepareSession(
        session,
        nextPath: track.path,
        showLoading: false,
      );
      await started.future;
      await AppCacheService.clearTemporaryCaches();
      expect(await cached.exists(), isTrue);
      release.complete();
      expect(await preparation, isFalse);
      expect(session.loadedPath, isNull);
      expect(session.pendingNativeTrackPath, isNull);
      expect(session.playbackRequested, isFalse);
      await AppCacheService.clearTemporaryCaches();
      expect(await cached.exists(), isFalse);
    });
  });

  group('multi-session playback stability', () {
    test(
      'renaming a queued track updates native queue without restarting current',
      () async {
        MusicTrack track(String path) => MusicTrack(
          path: PathMatcher.normalize(path),
          displayName: path,
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final first = track('/music/first.mp3');
        final second = track('/music/second.mp3');
        final session = runtimeGraph.playback.createTrackSession(
          first,
          customQueueTracks: [first, second],
        )..loadedPath = first.path;
        session.setOptimisticPosition(const Duration(seconds: 42));
        final queues = <Map<Object?, Object?>>[];
        var preparations = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.updateQueue) {
                queues.add(Map<Object?, Object?>.from(call.arguments as Map));
              }
              if (call.method == NativePlaybackMethod.prepareSession) {
                preparations++;
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        await runtimeGraph.playback.retargetPath(
          second.path,
          '/music/renamed.mp3',
        );

        expect(preparations, 0);
        expect(queues, hasLength(1));
        expect(
          (queues.single['queue'] as List).last['path'],
          PathMatcher.normalize('/music/renamed.mp3'),
        );
        expect(session.currentTrackPath, first.path);
        expect(session.position, const Duration(seconds: 42));
      },
    );

    for (final playing in [false, true]) {
      test('retarget reload preserves position and playing=$playing', () async {
        final track = MusicTrack(
          path: PathMatcher.normalize('/music/old/01.mp3'),
          displayName: '01',
          groupKey: '/music/old',
          groupTitle: 'Old',
          groupSubtitle: '',
          isSingle: false,
        );
        final session = runtimeGraph.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        )..loadedPath = track.path;
        session.setOptimisticPosition(const Duration(seconds: 42));
        session.setOptimisticState(playing: playing);
        final preparations = <Map<Object?, Object?>>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession) {
                preparations.add(
                  Map<Object?, Object?>.from(call.arguments as Map),
                );
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        await runtimeGraph.playback.retargetPath('/music/old', '/music/new');

        expect(preparations, hasLength(playing ? 1 : 0));
        if (playing) {
          expect(preparations.single['startPositionMs'], 42000);
          expect(
            preparations.single['path'],
            PathMatcher.normalize('/music/new/01.mp3'),
          );
        } else {
          expect(session.loadedPath, isNull);
        }
        expect(session.position, const Duration(seconds: 42));
        expect(session.playbackRequested, playing);
      });
    }

    test('initial state has no active sessions', () {
      expect(runtimeGraph.playback.activeSessions, isEmpty);
    });

    test('retarget invalidates an in-flight initial native prepare', () async {
      final track = testMusicTrack(
        name: 'Old',
        path: PathMatcher.normalize('/music/old/01.mp3'),
        groupKey: '/music/old',
        groupTitle: 'Old',
        isSingle: true,
      );
      final nextPath = PathMatcher.normalize('/music/new/01.mp3');
      final session = runtimeGraph.playback.createTrackSession(
        track,
        customQueueTracks: [track],
      );
      final oldStarted = Completer<void>();
      final newStarted = Completer<void>();
      final releaseOld = Completer<void>();
      final releaseNew = Completer<void>();
      final preparedPaths = <String>[];
      final playedPaths = <String?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            final arguments = call.arguments as Map<Object?, Object?>?;
            if (call.method == NativePlaybackMethod.prepareSession) {
              final sourcePath = arguments!['path'] as String;
              preparedPaths.add(sourcePath);
              if (sourcePath == track.path) {
                oldStarted.complete();
                await releaseOld.future;
              } else {
                newStarted.complete();
                await releaseNew.future;
              }
              return <String, Object?>{
                'ok': true,
                'value': <String, Object?>{
                  'sessionId': session.id,
                  'path': sourcePath,
                  'playing': false,
                  'playWhenReady': false,
                  'processingState': 'ready',
                  'positionMs': 0,
                  'bufferedPositionMs': 0,
                  'volume': 1.0,
                  'channelSwap': false,
                },
              };
            }
            if (call.method == NativePlaybackMethod.play) {
              playedPaths.add(session.loadedPath);
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      addTearDown(() {
        if (!releaseOld.isCompleted) releaseOld.complete();
        if (!releaseNew.isCompleted) releaseNew.complete();
      });

      final oldPrepare = runtimeGraph.playbackCommands.prepareAndPlay(
        session,
        nextPath: track.path,
      );
      await oldStarted.future;
      final retarget = runtimeGraph.playback.retargetPath(
        '/music/old',
        '/music/new',
      );
      await newStarted.future;
      releaseOld.complete();
      expect(await oldPrepare, isFalse);
      expect(session.currentTrackPath, nextPath);
      expect(session.loadedPath, isNull);
      expect(playedPaths, isEmpty);

      releaseNew.complete();
      await retarget;
      expect(preparedPaths, [track.path, nextPath]);
      expect(session.currentTrackPath, nextPath);
      expect(session.loadedPath, nextPath);
      expect(playedPaths, [nextPath]);
    });

    test(
      'retarget leaves a cold paused session without a native player',
      () async {
        final track = testMusicTrack(
          name: 'Paused',
          path: PathMatcher.normalize('/music/old/paused.mp3'),
          groupKey: '/music/old',
          groupTitle: 'Old',
          isSingle: true,
        );
        final session = runtimeGraph.playback.createTrackSession(
          track,
          customQueueTracks: [track],
        );
        var preparations = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession) {
                preparations++;
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        await runtimeGraph.playback.retargetPath('/music/old', '/music/new');

        expect(preparations, 0);
        expect(session.loadedPath, isNull);
        expect(session.playbackRequested, isFalse);
        expect(
          session.currentTrackPath,
          PathMatcher.normalize('/music/new/paused.mp3'),
        );
      },
    );

    test('retarget does not await another session preparation', () async {
      final otherTrack = testMusicTrack(
        name: 'Other',
        path: PathMatcher.normalize('/other/loading.mp3'),
        groupKey: '/other',
        groupTitle: 'Other',
        isSingle: true,
      );
      final targetTrack = testMusicTrack(
        name: 'Target',
        path: PathMatcher.normalize('/music/old/target.mp3'),
        groupKey: '/music/old',
        groupTitle: 'Old',
        isSingle: true,
      );
      final target = runtimeGraph.playback.createTrackSession(
        targetTrack,
        customQueueTracks: [targetTrack],
      )..loadedPath = targetTrack.path;
      target.setOptimisticState(playing: true);
      final otherStarted = Completer<void>();
      final targetPrepared = Completer<void>();
      final releaseOther = Completer<void>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) {
              final arguments = call.arguments as Map<Object?, Object?>;
              if (arguments['path'] == otherTrack.path) {
                otherStarted.complete();
                await releaseOther.future;
              } else {
                targetPrepared.complete();
              }
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      addTearDown(() {
        if (!releaseOther.isCompleted) releaseOther.complete();
      });
      await runtimeGraph.playback.spawnSession(otherTrack, autoPlay: true);
      await otherStarted.future;

      var retargetFinished = false;
      final retarget = runtimeGraph.playback
          .retargetPath('/music/old', '/music/new')
          .then((_) => retargetFinished = true);
      await targetPrepared.future;
      await Future<void>.delayed(Duration.zero);
      try {
        expect(retargetFinished, isTrue);
        expect(releaseOther.isCompleted, isFalse);
        expect(
          target.loadedPath,
          PathMatcher.normalize('/music/new/target.mp3'),
        );
      } finally {
        releaseOther.complete();
        await runtimeGraph.playback.pendingSessionPreparation;
        await retarget;
      }
    });

    test(
      'runtime restore keeps a surviving native session authoritative',
      () async {
        final track = MusicTrack(
          path: '/music/native-survives.mp3',
          displayName: 'Native Survives',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final session = PlaybackSession(
          id: 'native-survives',
          currentTrackPath: track.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 0.4,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
          customQueueTracks: <MusicTrack>[track],
        );
        runtimeGraph.playback.registerSession(session);
        var prepareCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession) {
                prepareCalls++;
              }
              if (call.method == NativePlaybackMethod.snapshot) {
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'focusedSessionId': session.id,
                    'sessions': <Object?>[
                      <String, Object?>{
                        'sessionId': session.id,
                        'path': track.path,
                        'playing': true,
                        'playWhenReady': true,
                        'processingState': 'ready',
                        'positionMs': 42000,
                        'bufferedPositionMs': 50000,
                        'volume': 0.8,
                        'speed': 1.25,
                        'boostGain': 1.0,
                        'channelSwap': false,
                        'queueIndex': 0,
                      },
                    ],
                  },
                };
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        await runtimeGraph.playbackCommands.restorePersistedRuntime(
          <PlaybackSession>[session],
          focusedSessionId: session.id,
        );

        expect(prepareCalls, 0);
        expect(session.state.playing, isTrue);
        expect(session.position, const Duration(seconds: 42));
        expect(session.volume, 0.8);
        expect(session.speed, 1.25);
        expect(runtimeGraph.notifications.focusedSessionId, session.id);
      },
    );

    test(
      'runtime restore leaves missing native sessions as cold definitions',
      () async {
        final track = MusicTrack(
          path: '/music/native-missing.mp3',
          displayName: 'Native Missing',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final session = PlaybackSession(
          id: 'native-missing',
          currentTrackPath: track.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
          customQueueTracks: <MusicTrack>[track],
        );
        runtimeGraph.playback.registerSession(session);
        var prepareCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.snapshot) {
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{'sessions': const <Object?>[]},
                };
              }
              if (call.method == NativePlaybackMethod.prepareSession) {
                prepareCalls++;
                final arguments = call.arguments as Map<Object?, Object?>;
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': session.id,
                    'path': track.path,
                    'uri': arguments['uri'],
                    'playing': false,
                    'playWhenReady': false,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'volume': 1.0,
                    'boostGain': 1.0,
                    'channelSwap': false,
                  },
                };
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        await runtimeGraph.playbackCommands.restorePersistedRuntime(
          <PlaybackSession>[session],
          focusedSessionId: session.id,
        );

        expect(prepareCalls, 0);
        expect(session.loadedPath, isNull);
      },
    );

    test(
      'runtime restore does not prepare when native snapshot is unavailable',
      () async {
        final track = MusicTrack(
          path: '/music/native-snapshot-unavailable.mp3',
          displayName: 'Native Snapshot Unavailable',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final session = PlaybackSession(
          id: 'native-snapshot-unavailable',
          currentTrackPath: track.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
          customQueueTracks: <MusicTrack>[track],
        );
        runtimeGraph.playback.registerSession(session);
        var prepareCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              if (call.method == NativePlaybackMethod.prepareSession) {
                prepareCalls++;
              }
              return <String, Object?>{
                'ok': false,
                'errorCode': 'service_unavailable',
                'error': 'Native playback service is not ready.',
              };
            });

        await runtimeGraph.playbackCommands.restorePersistedRuntime(
          <PlaybackSession>[session],
          focusedSessionId: session.id,
        );

        expect(prepareCalls, 0);
        expect(session.loadedPath, isNull);
      },
    );

    test('headphone policy rejection never retries or reopens the source', () async {
      var prepares = 0;
      var plays = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) prepares++;
            if (call.method == NativePlaybackMethod.play) {
              plays++;
              return {'ok': false, 'errorCode': 'player_error', 'error': headphonesRequired};
            }
            return {'ok': true, 'value': null};
          });
      final playback = runtimeGraph.playback;
      await playback.spawnSession(queueTrack('headphones'), autoPlay: true);
      await playback.pendingSessionPreparation;
      final session = playback.activeSessions.single;
      expect(session.playbackError, headphonesRequired);
      expect(session.playbackRequested, isFalse);
      expect(prepares, 1);
      expect(plays, 1);
    });

    test('added sessions stay paused unless playback is requested', () async {
      var prepareCalls = 0;
      var playCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) {
              prepareCalls++;
            } else if (call.method == NativePlaybackMethod.play) {
              playCalls++;
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      final track = MusicTrack(
        path: '/music/auto-play-setting.mp3',
        displayName: 'Auto Play Setting',
        groupKey: '/music',
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );

      await runtimeGraph.playback.spawnSession(track);
      await runtimeGraph.playback.pendingSessionPreparation;
      expect(prepareCalls, 0);
      expect(playCalls, 0);

      await runtimeGraph.playback.spawnSession(track, autoPlay: true);
      for (var i = 0; i < 20 && playCalls < 1; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(prepareCalls, 1);
      expect(playCalls, 1);
    });

    test('ASMR.ONE playback cache setting is enabled by default', () async {
      expect(runtimeGraph.settings.asmrPlaybackCacheEnabled, isTrue);

      await runtimeGraph.settings.setAsmrPlaybackCacheEnabled(false);

      expect(runtimeGraph.settings.asmrPlaybackCacheEnabled, isFalse);
      expect(
        runtimeGraph.settings.slice.stream,
        emits(
          isA<SettingsState>().having(
            (state) => state.asmrPlaybackCacheEnabled,
            'asmr playback cache',
            isFalse,
          ),
        ),
      );
    });

    test('pausing during preparation cancels the pending autoplay', () async {
      final prepareStarted = Completer<void>();
      final prepareResponse = Completer<Object?>();
      var playCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            if (call.method == NativePlaybackMethod.prepareSession) {
              if (!prepareStarted.isCompleted) prepareStarted.complete();
              return prepareResponse.future;
            }
            if (call.method == NativePlaybackMethod.pause) {
              return <String, Object?>{
                'ok': false,
                'error': 'Session is still preparing.',
              };
            }
            if (call.method == NativePlaybackMethod.play) {
              playCalls++;
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      final track = MusicTrack(
        path: '/music/cancel-preparation.mp3',
        displayName: 'Cancel Preparation',
        groupKey: '/music',
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );

      await runtimeGraph.playback.spawnSession(track, autoPlay: true);
      await prepareStarted.future;
      final session = runtimeGraph.playback.activeSessions.single;
      expect(session.playbackRequested, isTrue);
      expect(session.isLoading, isTrue);

      await runtimeGraph.playback.toggleSessionPlayPause(session.id);
      expect(session.playbackRequested, isFalse);

      prepareResponse.complete(<String, Object?>{
        'ok': true,
        'value': <String, Object?>{
          'sessionId': session.id,
          'path': track.path,
          'uri': Uri.file(track.path).toString(),
          'playing': false,
          'playWhenReady': false,
          'processingState': 'ready',
          'positionMs': 0,
          'bufferedPositionMs': 0,
          'durationMs': 1000,
          'volume': 1.0,
          'channelSwap': false,
        },
      });
      await runtimeGraph.playback.pendingSessionPreparation;

      expect(session.playbackRequested, isFalse);
      expect(playCalls, 0);
    });

    test('toggling play-pause with unknown id does not throw', () {
      runtimeGraph.playback.toggleSessionPlayPause('non_existent_session');
      expect(runtimeGraph.playback.activeSessions, isEmpty);
    });

    test(
      'recovers from unknown native session by re-preparing and playing',
      () async {
        var playCallCount = 0;
        var prepareCallCount = 0;
        var failNextPlay = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              final arguments = call.arguments as Map<Object?, Object?>?;
              final sessionId = arguments?['sessionId'] as String? ?? '';
              final path = arguments?['path'] as String? ?? '';
              final commandId = arguments?['transportCommandId'] as int?;
              if (call.method == NativePlaybackMethod.prepareSession) {
                prepareCallCount++;
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': sessionId,
                    'path': path,
                    'uri': arguments?['uri'] as String?,
                    'playing': false,
                    'playWhenReady': false,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'durationMs': 1000,
                    'volume': 1.0,
                    'channelSwap': false,
                  },
                };
              }
              if (call.method == NativePlaybackMethod.pause) {
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': sessionId,
                    'path': path,
                    'uri': arguments?['uri'] as String?,
                    'playing': false,
                    'playWhenReady': false,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'durationMs': 1000,
                    'volume': 1.0,
                    'channelSwap': false,
                    'transportCommandId': commandId,
                  },
                };
              }
              if (call.method == NativePlaybackMethod.play) {
                playCallCount++;
                if (failNextPlay) {
                  failNextPlay = false;
                  return <String, Object?>{
                    'ok': false,
                    'errorCode': 'unknown_session',
                    'error': 'Unknown session.',
                  };
                }
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': sessionId,
                    'path': path,
                    'uri': arguments?['uri'] as String?,
                    'playing': true,
                    'playWhenReady': true,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'durationMs': 1000,
                    'volume': 1.0,
                    'channelSwap': false,
                    'transportCommandId': commandId,
                  },
                };
              }
              return <String, Object?>{'ok': true, 'value': null};
            });

        final track = MusicTrack(
          path: '/music/recoverable-track.mp3',
          displayName: 'Recoverable',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );

        await runtimeGraph.playback.spawnSession(track, autoPlay: true);
        final session = runtimeGraph.playback.activeSessions.single;
        await runtimeGraph.playback.pendingSessionPreparation;

        // The loaded runtime disappears before the next native play reaches it.
        // Keep its local loaded marker to exercise unknown-session recovery.
        session.setOptimisticState(playing: false);
        session.confirmPaused();
        expect(session.loadedPath, isNotNull);

        final initialPrepareCount = prepareCallCount;
        final initialPlayCount = playCallCount;

        // Simulate native service restart where native session was lost:
        // Next play call will fail with unknown_session, triggering re-preparation and successful playback.
        failNextPlay = true;
        await runtimeGraph.playback.toggleSessionPlayPause(session.id);
        await runtimeGraph.playback.pendingSessionPreparation;

        expect(prepareCallCount, initialPrepareCount + 1);
        expect(playCallCount, initialPlayCount + 2);
        expect(session.effectivePlaying, isTrue);
      },
    );

    test('playback starts without pausing another active session', () async {
      Map<Object?, Object?>? playArguments;
      var pauseCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            final arguments = call.arguments as Map<Object?, Object?>?;
            if (call.method == NativePlaybackMethod.pause) {
              pauseCalls++;
            }
            if (call.method == NativePlaybackMethod.play) {
              playArguments = arguments;
            }
            if (call.method == NativePlaybackMethod.prepareSession ||
                call.method == NativePlaybackMethod.play) {
              final sessionId = arguments?['sessionId'] as String;
              final path = arguments?['path'] as String? ?? '';
              final commandId = arguments?['transportCommandId'] as int?;
              return <String, Object?>{
                'ok': true,
                'value': <String, Object?>{
                  'sessionId': sessionId,
                  'path': path,
                  'uri': arguments?['uri'] as String?,
                  'playing': call.method == NativePlaybackMethod.play,
                  'playWhenReady': call.method == NativePlaybackMethod.play,
                  'processingState': 'ready',
                  'positionMs': 0,
                  'bufferedPositionMs': 0,
                  'durationMs': 1000,
                  'volume': 1.0,
                  'channelSwap': false,
                  'transportCommandId': commandId,
                },
              };
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      final firstTrack = MusicTrack(
        path: '/music/exclusive-first.mp3',
        displayName: 'First',
        groupKey: '/music',
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );
      final secondTrack = MusicTrack(
        path: '/music/exclusive-second.mp3',
        displayName: 'Second',
        groupKey: '/music',
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );

      await runtimeGraph.playback.spawnSession(firstTrack, autoPlay: false);
      await runtimeGraph.playback.spawnSession(secondTrack, autoPlay: false);
      final firstSession = runtimeGraph.playback.activeSessions.firstWhere(
        (session) => PathMatcher.equalsNormalized(
          session.currentTrackPath,
          firstTrack.path,
        ),
      );
      final secondSession = runtimeGraph.playback.activeSessions.firstWhere(
        (session) => PathMatcher.equalsNormalized(
          session.currentTrackPath,
          secondTrack.path,
        ),
      );
      firstSession.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );

      final toggle = runtimeGraph.playback.toggleSessionPlayPause(
        secondSession.id,
      );
      expect(firstSession.effectivePlaying, isTrue);
      expect(secondSession.playbackRequested, isTrue);
      await toggle;

      expect(firstSession.effectivePlaying, isTrue);
      expect(pauseCalls, 0);
      expect(playArguments?['exclusive'], isFalse);
      expect(playArguments?['transportCommandId'], isPositive);
    });

    test('rapid play pause play keeps the latest intent', () async {
      final playCalls = <Map<Object?, Object?>>[];
      final playResponses = <Completer<Object?>>[];
      final preparationStarted = Completer<void>();
      final releasePreparation = Completer<void>();
      final firstPlayStarted = Completer<void>();
      final pauseStarted = Completer<void>();
      final lastPlayStarted = Completer<void>();
      Map<Object?, Object?>? pauseCall;
      final pauseResponse = Completer<Object?>();

      Map<String, Object?> snapshotFor(
        Map<Object?, Object?> arguments, {
        required bool playing,
      }) {
        return <String, Object?>{
          'sessionId': arguments['sessionId'] as String,
          'playing': playing,
          'playWhenReady': playing,
          'processingState': 'ready',
          'positionMs': 0,
          'bufferedPositionMs': 0,
          'durationMs': 1000,
          'volume': 1.0,
          'channelSwap': false,
          'transportCommandId': arguments['transportCommandId'] as int,
        };
      }

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            final arguments = call.arguments as Map<Object?, Object?>?;
            if (call.method == NativePlaybackMethod.prepareSession) {
              preparationStarted.complete();
              await releasePreparation.future;
              return <String, Object?>{
                'ok': true,
                'value': <String, Object?>{
                  'sessionId': arguments?['sessionId'] as String,
                  'path': arguments?['path'] as String,
                  'uri': arguments?['uri'] as String,
                  'playing': false,
                  'playWhenReady': false,
                  'processingState': 'ready',
                  'positionMs': 0,
                  'bufferedPositionMs': 0,
                  'durationMs': 1000,
                  'volume': 1.0,
                  'channelSwap': false,
                },
              };
            }
            if (call.method == NativePlaybackMethod.play) {
              final completer = Completer<Object?>();
              playCalls.add(arguments!);
              playResponses.add(completer);
              if (playCalls.length == 1) {
                firstPlayStarted.complete();
              } else {
                lastPlayStarted.complete();
              }
              return completer.future;
            }
            if (call.method == NativePlaybackMethod.pause) {
              pauseCall = arguments;
              pauseStarted.complete();
              return pauseResponse.future;
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      final track = MusicTrack(
        path: '/music/rapid-toggle.mp3',
        displayName: 'Rapid Toggle',
        groupKey: '/music',
        groupTitle: 'Music',
        groupSubtitle: '',
        isSingle: true,
      );
      await runtimeGraph.playback.spawnSession(track, autoPlay: false);
      final session = runtimeGraph.playback.activeSessions.single;

      final firstPlay = runtimeGraph.playback.toggleSessionPlayPause(
        session.id,
      );
      // Cold preparation can outlast any fixed number of event-loop turns.
      await preparationStarted.future;
      expect(session.isLoading, isTrue);
      expect(playCalls, isEmpty);
      releasePreparation.complete();
      await firstPlayStarted.future;
      expect(session.effectivePlaying, isTrue);

      final pause = runtimeGraph.playback.toggleSessionPlayPause(session.id);
      await pauseStarted.future;
      expect(session.effectivePlaying, isFalse);

      final lastPlay = runtimeGraph.playback.toggleSessionPlayPause(session.id);
      await lastPlayStarted.future;
      expect(playCalls, hasLength(2));
      expect(session.effectivePlaying, isTrue);

      final firstPlayCall = playCalls.first;
      final lastPlayCall = playCalls.last;
      playResponses.last.complete(<String, Object?>{
        'ok': true,
        'value': snapshotFor(lastPlayCall, playing: true),
      });
      pauseResponse.complete(<String, Object?>{
        'ok': true,
        'value': snapshotFor(pauseCall!, playing: false),
      });
      playResponses.first.complete(<String, Object?>{
        'ok': true,
        'value': snapshotFor(firstPlayCall, playing: true),
      });
      await Future.wait([firstPlay, pause, lastPlay]);

      expect(
        (firstPlayCall['transportCommandId'] as int) <
            (pauseCall!['transportCommandId'] as int),
        isTrue,
      );
      expect(
        (pauseCall!['transportCommandId'] as int) <
            (lastPlayCall['transportCommandId'] as int),
        isTrue,
      );
      expect(session.effectivePlaying, isTrue);
      expect(session.state.playing, isTrue);
    });

    test(
      'stale prepare cannot target a replacement session with the same id',
      () async {
        final oldTrack = MusicTrack(
          path: '/music/old-session.mp3',
          displayName: 'Old session',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final replacementTrack = MusicTrack(
          path: '/music/replacement-session.mp3',
          displayName: 'Replacement session',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );
        final prepareStarted = Completer<void>();
        final releasePrepare = Completer<void>();
        var playCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              final arguments = call.arguments as Map<Object?, Object?>?;
              if (call.method == NativePlaybackMethod.prepareSession) {
                if (!prepareStarted.isCompleted) prepareStarted.complete();
                await releasePrepare.future;
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': arguments?['sessionId'] as String,
                    'path': arguments?['path'] as String,
                    'uri': arguments?['uri'] as String,
                    'playing': false,
                    'playWhenReady': false,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'volume': 1.0,
                    'channelSwap': false,
                  },
                };
              }
              if (call.method == NativePlaybackMethod.play) playCalls++;
              return <String, Object?>{'ok': true, 'value': null};
            });
        final oldSession = PlaybackSession(
          id: 'reused-session-id',
          currentTrackPath: oldTrack.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
          customQueueTracks: <MusicTrack>[oldTrack],
        );
        runtimeGraph.playback.registerSession(oldSession);

        final prepareFuture = runtimeGraph.playbackCommands.prepareAndPlay(
          oldSession,
          nextPath: oldTrack.path,
        );
        await prepareStarted.future;
        final resetFuture = runtimeGraph.playback.resetPersistedState();
        expect(oldSession.isDisposed, isTrue);
        final replacementSession = PlaybackSession(
          id: oldSession.id,
          currentTrackPath: replacementTrack.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026, 1, 2),
          state: const PlayerState(false, ProcessingState.idle),
          customQueueTracks: <MusicTrack>[replacementTrack],
        );
        runtimeGraph.playback.registerSession(replacementSession);

        releasePrepare.complete();

        expect(await prepareFuture, isFalse);
        await resetFuture;
        expect(playCalls, 0);
        expect(replacementSession.currentTrackPath, replacementTrack.path);
        expect(replacementSession.loadedPath, isNull);
        expect(replacementSession.isLoading, isFalse);
      },
    );

    testWidgets(
      'defers Windows media control sync while scrolling interaction is active',
      (tester) async {
        var notificationSyncCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(notificationsChannel, (call) async {
              if (call.method ==
                  NotificationsMethod.syncUnifiedPlaybackNotifications) {
                notificationSyncCalls++;
              }
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              return <String, Object?>{'ok': true, 'value': null};
            });

        await tester.runAsync(runtimeGraph.runtime.dispose);
        final notificationStateService = NotificationCoordinatorService();
        // Settings disposal must await futures created outside FakeAsync.
        runtimeGraph = (await tester.runAsync(
          () async => createTestRuntimeGraph(
            notificationStateService: notificationStateService,
            notificationService: PlaybackNotificationService(
              notificationsPlatformService: NotificationsPlatformService(
                channel: notificationsChannel,
                isWindowsOverride: true,
                timeout: const Duration(milliseconds: 50),
              ),
            ),
            persistenceRepository: TestPersistenceRepository(
              database: AppDatabase.test(db),
            ),
          ),
        ))!;
        fixture.bindRuntimeGraph(runtimeGraph);
        final libraryCovers = LibraryCoverUiController(
          library: runtimeGraph.library,
        );
        final effectsController = AppInteractionEffectsController(
          library: runtimeGraph.library,
          libraryCovers: libraryCovers,
          notifications: runtimeGraph.notifications,
          warmup: runtimeGraph.warmup,
        );
        addTearDown(() {
          effectsController.dispose();
          unawaited(libraryCovers.dispose());
        });
        runtimeGraph.playback.configurePersistence(enabled: false);
        final track = MusicTrack(
          path: '/music/notification-scroll.mp3',
          displayName: 'Notification Scroll',
          groupKey: '/music',
          groupTitle: 'Music',
          groupSubtitle: '',
          isSingle: true,
        );

        final interactionSource = Object();
        final coordinator = UiInteractionCoordinator.instance;
        coordinator.beginInteraction(interactionSource);
        addTearDown(() => coordinator.cancelInteraction(interactionSource));

        await runtimeGraph.playback.spawnSession(track, autoPlay: false);
        await tester.pump(const Duration(milliseconds: 140));
        expect(notificationSyncCalls, 1);

        // Non-runtime notification refreshes still defer while interacting.
        runtimeGraph.notifications.syncPlaybackState(immediateUnifiedSync: true);
        await tester.pump(const Duration(milliseconds: 140));
        expect(notificationSyncCalls, 1);

        coordinator.endInteraction(interactionSource);
        await tester.pump(const Duration(milliseconds: 170));
        await tester.pump();

        expect(notificationSyncCalls, 2);
        expect(
          notificationStateService.synchronizationPendingWhilePaused,
          isFalse,
        );
        await tester.runAsync(runtimeGraph.runtime.dispose);
      },
      variant: kWindowsPlatform,
    );

    test('sessionById returns null for unknown id', () {
      expect(runtimeGraph.playback.sessionById('nonexistent'), isNull);
    });

    test(
      'failed queue prepare restores the previous native track without committing target state',
      () async {
        runtimeGraph.playback.configurePersistence(enabled: true);
        final first = MusicTrack(
          path: 'https://example.com/transaction-a.mp3',
          displayName: 'A',
          groupKey: 'transaction',
          groupTitle: 'Transaction',
          groupSubtitle: 'Transaction',
          isSingle: false,
          duration: const Duration(minutes: 3),
        );
        final second = MusicTrack(
          path: 'https://example.com/transaction-b.mp3',
          displayName: 'B',
          groupKey: 'transaction',
          groupTitle: 'Transaction',
          groupSubtitle: 'Transaction',
          isSingle: false,
          duration: const Duration(minutes: 4),
        );
        final preparedPaths = <String>[];
        var restoreCalls = 0;

        Map<String, Object?> snapshot(
          String pathValue, {
          bool playing = false,
        }) {
          return <String, Object?>{
            'sessionId': runtimeGraph.playback.activeSessions.single.id,
            'uri': pathValue,
            'path': pathValue,
            'title': pathValue == first.path ? 'A' : 'B',
            'playing': playing,
            'playWhenReady': playing,
            'processingState': 'ready',
            'positionMs': pathValue == first.path
                ? const Duration(seconds: 47).inMilliseconds
                : 0,
            'bufferedPositionMs': 0,
            'durationMs': pathValue == first.path
                ? first.duration.inMilliseconds
                : second.duration.inMilliseconds,
            'volume': 1.0,
            'speed': 1.0,
            'boostGain': 1.0,
            'channelSwap': false,
            'queueIndex': pathValue == first.path ? 0 : 1,
          };
        }

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              final args =
                  (call.arguments as Map<Object?, Object?>?) ?? const {};
              switch (call.method) {
                case NativePlaybackMethod.prepareSession:
                  final requestedPath = args['path'] as String;
                  preparedPaths.add(requestedPath);
                  if (requestedPath == second.path) {
                    return <String, Object?>{
                      'ok': false,
                      'error': 'injected prepare failure',
                    };
                  }
                  if (preparedPaths.length > 1) restoreCalls++;
                  return <String, Object?>{
                    'ok': true,
                    'value': snapshot(first.path),
                  };
                case NativePlaybackMethod.play:
                  return <String, Object?>{
                    'ok': true,
                    'value': <String, Object?>{
                      ...snapshot(first.path, playing: true),
                      'transportCommandId': args['transportCommandId'],
                    },
                  };
                default:
                  return <String, Object?>{'ok': true, 'value': null};
              }
            });

        runtimeGraph.library.addTracks(
          <MusicTrack>[first, second],
          persist: false,
        );
        await runtimeGraph.playback.spawnSessionWithQueue(<MusicTrack>[
          first,
          second,
        ], autoPlay: false);
        final session = runtimeGraph.playback.activeSessions.single;
        for (var i = 0; i < 50 && session.loadedPath == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        session.applyNativeSnapshot(
          NativePlaybackSnapshot.fromMap(snapshot(first.path, playing: true)),
        );

        await runtimeGraph.playback.switchSessionQueueTrack(session.id, 1);

        expect(session.currentTrackPath, first.path);
        expect(session.loadedPath, first.path);
        expect(session.position, const Duration(seconds: 47));
        expect(session.duration, first.duration);
        expect(session.currentQueueIndex, 0);
        expect(session.state.playing, isTrue);
        expect(session.playbackError, isNull);
        expect(restoreCalls, 1);
        await runtimeGraph.playback.toggleSessionPlayPause(session.id);
        expect(session.playbackRequested, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        final persisted = (await TestPersistenceRepository(
          database: AppDatabase.test(db),
        ).loadAllSessions()).single;
        expect(persisted.trackPath, first.path);
      },
    );

    test('timer fallback records only sessions that actually paused', () async {
      final first = MusicTrack(
        path: 'https://example.com/timer-a.mp3',
        displayName: 'A',
        groupKey: 'timer',
        groupTitle: 'Timer',
        groupSubtitle: 'Timer',
        isSingle: false,
      );
      final second = MusicTrack(
        path: 'https://example.com/timer-b.mp3',
        displayName: 'B',
        groupKey: 'timer',
        groupTitle: 'Timer',
        groupSubtitle: 'Timer',
        isSingle: false,
      );
      String? failingSessionId;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            final args = (call.arguments as Map<Object?, Object?>?) ?? const {};
            if (call.method == NativePlaybackMethod.pause &&
                args['sessionId'] == failingSessionId) {
              return <String, Object?>{
                'ok': false,
                'error': 'injected pause failure',
              };
            }
            if (call.method == NativePlaybackMethod.pause) {
              final sessionId = args['sessionId'] as String;
              final session = runtimeGraph.playback.sessionById(sessionId)!;
              return <String, Object?>{
                'ok': true,
                'value': <String, Object?>{
                  'sessionId': sessionId,
                  'path': session.currentTrackPath,
                  'uri': session.currentTrackPath,
                  'playing': false,
                  'playWhenReady': false,
                  'processingState': 'ready',
                  'positionMs': 0,
                  'bufferedPositionMs': 0,
                  'volume': 1.0,
                  'speed': 1.0,
                  'boostGain': 1.0,
                  'channelSwap': false,
                  'transportCommandId': args['transportCommandId'],
                },
              };
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
      runtimeGraph.library.addTracks(
        <MusicTrack>[first, second],
        persist: false,
      );
      await runtimeGraph.playback.spawnSession(first, autoPlay: false);
      await runtimeGraph.playback.spawnSession(second, autoPlay: false);
      for (
        var i = 0;
        i < 50 && runtimeGraph.playback.activeSessions.length < 2;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final sessions = runtimeGraph.playback.activeSessions.toList(
        growable: false,
      );
      failingSessionId = sessions[1].id;
      for (final session in sessions) {
        session.state = const PlayerState(true, ProcessingState.ready);
      }
      final future = DateTime.now().add(const Duration(minutes: 2));
      runtimeGraph.timer.setAutoResume(true, future.hour, future.minute);
      runtimeGraph.timer.configureTimer(
        TimerMode.manual,
        const Duration(milliseconds: 20),
      );
      runtimeGraph.timer.startCountdown();

      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(sessions[0].state.playing, isFalse);
      expect(sessions[1].state.playing, isTrue);
      final prefs = await SharedPreferences.getInstance();
      final runtime =
          json.decode(prefs.getString('timer_runtime_v1')!)
              as Map<String, dynamic>;
      expect(runtime['pausedSessionIds'], <Object?>[sessions[0].id]);
    });

    test(
      'overdue auto-resume retains only sessions that failed to restart',
      () async {
        final first = MusicTrack(
          path: 'https://example.com/resume-a.mp3',
          displayName: 'A',
          groupKey: 'resume',
          groupTitle: 'Resume',
          groupSubtitle: 'Resume',
          isSingle: false,
        );
        final second = MusicTrack(
          path: 'https://example.com/resume-b.mp3',
          displayName: 'B',
          groupKey: 'resume',
          groupTitle: 'Resume',
          groupSubtitle: 'Resume',
          isSingle: false,
        );
        String? failingSessionId;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              final args =
                  (call.arguments as Map<Object?, Object?>?) ?? const {};
              if (call.method == NativePlaybackMethod.play &&
                  args['sessionId'] == failingSessionId) {
                return <String, Object?>{
                  'ok': false,
                  'error': 'injected play failure',
                };
              }
              if (call.method == NativePlaybackMethod.play) {
                final sessionId = args['sessionId'] as String;
                final session = runtimeGraph.playback.sessionById(sessionId)!;
                return <String, Object?>{
                  'ok': true,
                  'value': <String, Object?>{
                    'sessionId': sessionId,
                    'path': session.currentTrackPath,
                    'uri': session.currentTrackPath,
                    'playing': true,
                    'playWhenReady': true,
                    'processingState': 'ready',
                    'positionMs': 0,
                    'bufferedPositionMs': 0,
                    'volume': 1.0,
                    'speed': 1.0,
                    'boostGain': 1.0,
                    'channelSwap': false,
                    'transportCommandId': args['transportCommandId'],
                  },
                };
              }
              return <String, Object?>{'ok': true, 'value': null};
            });
        runtimeGraph.library.addTracks(
          <MusicTrack>[first, second],
          persist: false,
        );
        await runtimeGraph.playback.spawnSession(first, autoPlay: false);
        await runtimeGraph.playback.spawnSession(second, autoPlay: false);
        final sessions = runtimeGraph.playback.activeSessions.toList(
          growable: false,
        );
        failingSessionId = sessions[1].id;
        for (final session in sessions) {
          session.state = const PlayerState(false, ProcessingState.ready);
        }
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'timer_runtime_v1',
          json.encode(<String, Object?>{
            'timerMode': TimerMode.manual.index,
            'timerDurationMs': 1000,
            'timerWaitingForPlayback': false,
            'timerEndsAtWallClockMs': null,
            'autoResumeEnabled': true,
            'autoResumeHour': 7,
            'autoResumeMinute': 0,
            'autoResumeAtMs': DateTime.now()
                .subtract(const Duration(minutes: 1))
                .millisecondsSinceEpoch,
            'pausedSessionIds': sessions.map((session) => session.id).toList(),
            'generation': 9,
          }),
        );

        await runtimeGraph.timer.loadRuntimeFromSystem();

        expect(sessions[0].state.playing, isTrue);
        expect(sessions[1].state.playing, isFalse);
        final runtime =
            json.decode(prefs.getString('timer_runtime_v1')!)
                as Map<String, dynamic>;
        expect(runtime['pausedSessionIds'], <Object?>[sessions[1].id]);
        expect(runtime['autoResumeAtMs'], isNotNull);
      },
    );

    test('trackByPath returns null for unknown path', () {
      expect(runtimeGraph.library.trackByPath('/nonexistent/path.mp3'), isNull);
    });

    test(
      'channel swap keeps current playback state when native reports transient completion',
      () async {
        var setAudioEffectsCalls = 0;
        bool? lastChannelSwapEnabled;

        final tempDir = await Directory.systemTemp.createTemp(
          'channel_swap_state_',
        );
        addTearDown(() async {
          for (var attempt = 0; attempt < 6; attempt++) {
            if (!await tempDir.exists()) return;
            try {
              await tempDir.delete(recursive: true);
              return;
            } on FileSystemException {
              if (attempt == 5) rethrow;
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          }
        });
        final trackFile = File(
          '${tempDir.path}${Platform.pathSeparator}track.mp3',
        );
        await trackFile.writeAsBytes(const <int>[1, 2, 3]);
        final track = MusicTrack(
          path: trackFile.path,
          displayName: 'track',
          groupKey: tempDir.path,
          groupTitle: 'Folder',
          groupSubtitle: tempDir.path,
          isSingle: true,
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
              switch (call.method) {
                case NativePlaybackMethod.prepareSession:
                  return <String, Object?>{'ok': true, 'value': null};
                case NativePlaybackMethod.setAudioEffects:
                  setAudioEffectsCalls++;
                  final args = call.arguments as Map<Object?, Object?>;
                  final effects = args['effects'] as Map<Object?, Object?>;
                  lastChannelSwapEnabled =
                      effects['channelSwapEnabled'] as bool?;
                  return <String, Object?>{
                    'ok': true,
                    'value': <String, Object?>{
                      'sessionId': args['sessionId'] as String,
                      'uri': Uri.file(trackFile.path).toString(),
                      'path': trackFile.path,
                      'title': 'track',
                      'playing': false,
                      'playWhenReady': false,
                      'processingState': 'completed',
                      'positionMs': 0,
                      'bufferedPositionMs': 0,
                      'durationMs': const Duration(minutes: 3).inMilliseconds,
                      'volume': 1.0,
                      'boostGain': 1.0,
                      'channelSwap': true,
                      'audioEffects': <String, Object?>{
                        'skipSilenceEnabled': false,
                        'noiseReductionEnabled': false,
                        'eqEnabled': false,
                        'eqBandLevels': <Object?>[],
                      },
                    },
                  };
                default:
                  return <String, Object?>{'ok': true, 'value': null};
              }
            });
        runtimeGraph.library.addTracks(
          <MusicTrack>[track],
          persist: false,
        );
        await runtimeGraph.playback.spawnSession(track, autoPlay: false);

        final session = runtimeGraph.playback.activeSessions.single;
        for (var i = 0; i < 20; i++) {
          if (session.loadedPath != null && !session.isLoading) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        session.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            uri: Uri.file(trackFile.path).toString(),
            path: trackFile.path,
            title: 'track',
            playing: true,
            playWhenReady: true,
            processingState: 'ready',
            position: const Duration(seconds: 42),
            bufferedPosition: const Duration(seconds: 45),
            duration: const Duration(minutes: 3),
            volume: 1.0,
            boostGain: 1.0,
            channelSwapEnabled: false,
          ),
        );
        await runtimeGraph.playback.setSessionChannelSwap(session.id, true);

        expect(setAudioEffectsCalls, 1);
        expect(lastChannelSwapEnabled, isTrue);
        expect(session.channelSwapEnabled, isTrue);
        expect(session.state.playing, isTrue);
        expect(session.state.processingState, ProcessingState.ready);
        expect(session.position, const Duration(seconds: 42));
      },
    );
  });

  group('native bridge session isolation', () {
    test('native snapshot updates only its target session', () async {
      final first = PlaybackSession(
        id: 'native_1',
        currentTrackPath: '/audio/first.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1.0,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.idle),
      );
      final second = PlaybackSession(
        id: 'native_2',
        currentTrackPath: '/audio/second.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 0.5,
        createdAt: DateTime(2026, 1, 2),
        state: const PlayerState(false, ProcessingState.idle),
      );
      addTearDown(first.shutdown);
      addTearDown(second.shutdown);

      final secondStates = <PlayerState>[];
      second.stateTransitionStream.listen((t) => secondStates.add(t.state));

      first.applyNativeSnapshot(
        NativePlaybackSnapshot(
          sessionId: 'native_1',
          uri: 'file:///audio/first.mp3',
          playing: true,
          playWhenReady: true,
          processingState: 'ready',
          position: const Duration(seconds: 5),
          bufferedPosition: const Duration(seconds: 10),
          duration: const Duration(minutes: 2),
          volume: 0.8,
          boostGain: 1.0,
          channelSwapEnabled: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(first.state.playing, isTrue);
      expect(first.volume, closeTo(0.8, 0.001));
      expect(second.state.playing, isFalse);
      expect(secondStates, isEmpty);
    });
  });

  group('optimistic playback state dedup', () {
    test('setOptimisticState only emits when values differ', () async {
      final session = PlaybackSession(
        id: 'opt_1',
        currentTrackPath: '/audio/opt.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1.0,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.idle),
      );
      addTearDown(session.shutdown);

      final states = <PlayerState>[];
      session.stateTransitionStream.listen((t) => states.add(t.state));

      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      // Identical values should not produce a second emission.
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.ready,
      );
      await Future<void>.delayed(Duration.zero);

      expect(states, hasLength(1));
      expect(session.state.playing, isTrue);
      expect(session.state.processingState, ProcessingState.ready);

      // A genuinely different processing state should emit.
      session.setOptimisticState(
        playing: true,
        processingState: ProcessingState.completed,
      );
      await Future<void>.delayed(Duration.zero);

      expect(states, hasLength(2));
      expect(session.state.processingState, ProcessingState.completed);
    });
  });

  test(
    'detached PlaybackQueue switch with autoPlay starts native playback',
    () async {
      final first = queueTrack('detached-a');
      final second = queueTrack('detached-b');
      runtimeGraph.library.addTracks([first, second], persist: false);
      final queue = runtimeGraph.playback.createPlaybackQueue('Queue');
      await runtimeGraph.playback.addTrackToPlaybackQueue(queue.id, first);
      await runtimeGraph.playback.addTrackToPlaybackQueue(queue.id, second);

      String? preparedPath;
      int? nativeQueueIndex;
      final playedPaths = <String?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePlaybackChannel, (call) async {
            final playing = call.method == NativePlaybackMethod.play;
            final arguments = call.arguments as Map;
            if (call.method == NativePlaybackMethod.prepareSession) {
              preparedPath = arguments['path'] as String;
              nativeQueueIndex = arguments['queueStartIndex'] as int?;
            } else if (playing) {
              playedPaths.add(preparedPath);
            } else {
              if (call.method == NativePlaybackMethod.updateQueue) {
                nativeQueueIndex = arguments['queueStartIndex'] as int?;
              }
              return {'ok': true, 'value': null};
            }
            return {
              'ok': true,
              'value': {
                'sessionId': arguments['sessionId'],
                'path': preparedPath,
                'playing': playing,
                'playWhenReady': playing,
                'processingState': 'ready',
                'durationMs': 10000,
                'queueIndex': nativeQueueIndex,
                'transportCommandId': arguments['transportCommandId'],
              },
            };
          });

      await runtimeGraph.playback.toggleSessionPlayPause(queue.id);
      expect(playedPaths, [first.path]);

      final firstEntryId = queue.playbackQueue!.entries.first.id;
      await runtimeGraph.playback.removePlaybackQueueEntry(
        queue.id,
        firstEntryId,
      );
      expect(queue.hasDetachedQueueTrack, isTrue);
      expect(queue.playbackRequested, isTrue);

      await runtimeGraph.playback.seekSessionToNext(queue.id);
      expect(queue.hasDetachedQueueTrack, isFalse);
      expect(queue.currentTrackPath, second.path);
      expect(queue.playbackRequested, isTrue);
      expect(playedPaths, [first.path, second.path]);
    },
  );
}
