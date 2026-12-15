import 'dart:async';

import 'package:doujin_audio/app/application/app_runtime_lifecycle.dart';
import 'package:doujin_audio/app/application/windows_runtime_binding.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/notification_facade.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_persistence_repository.dart';
import 'support/test_playback_commands.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('doujin_audio/windows_desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('taskbar play restores only sessions it paused', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'ready');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final native = _RecordingNativeRepository();
    final playback = PlaybackFacade.create(
      databaseRepository: TestPersistenceRepository(),
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final notifications = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    final timer = TimerFacade.create();
    addTearDown(() async {
      await notifications.dispose();
      await playback.dispose();
    });

    final resumed = <String>[];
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
            if (autoPlay) {
              resumed.add(session.id);
              session.loadedPath = nextPath;
              session.setOptimisticState(playing: true);
            }
            return true;
          },
      pauseSession: (_) async {},
      startSession: (session, {required shouldStartTriggerCountdown}) async {
        resumed.add(session.id);
        session.setOptimisticState(playing: true);
        return true;
      },
      resolveAdvance: (_, {required forward}) => null,
      hasAdjacent: (_, {required forward}) => false,
    );
    for (final (id, playing) in [
      ('first', true),
      ('second', false),
      ('third', true),
    ]) {
      playback.registerSession(
        PlaybackSession(
          id: id,
          currentTrackPath: '/$id.mp3',
          loopMode: SessionLoopMode.folderSequential,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026),
          state: PlayerState(playing, ProcessingState.ready),
        ),
      );
    }
    final desktop = WindowsRuntimeBinding();
    await desktop.attach();
    desktop.bindRuntime(
      runtime: _NoopRuntime(),
      playback: playback,
      notifications: notifications,
      timer: timer,
    );
    await desktop.initializeRuntime(() async {});

    await _sendDesktopAction(channel, 'deviceDisconnected');
    expect(native.deviceDisconnectCount, 1);

    native.failPauseAll = true;
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(playback.sessionById('first')!.state.playing, isTrue);

    native.pausedSnapshots = [
      NativePlaybackSnapshot(
        sessionId: 'first',
        path: '/first.mp3',
        playing: false,
        playWhenReady: false,
        processingState: 'ready',
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
      ),
    ];
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(playback.sessionById('first')!.state.playing, isFalse);
    expect(playback.sessionById('third')!.state.playing, isTrue);

    native.failPauseAll = false;
    native.pausedSnapshots = const [];
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(native.pauseAllCount, 3);
    expect(playback.sessions.values.every((s) => !s.state.playing), isTrue);

    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(resumed, ['first', 'third']);
    expect(playback.sessionById('second')!.state.playing, isFalse);

    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(native.pauseAllCount, 4);
    await playback.removeSession('third');
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(resumed, ['first', 'third', 'first']);

    await _sendDesktopAction(channel, 'taskbarToggle');
    await playback.toggleSessionPlayPause('second');
    resumed.clear();
    await _sendDesktopAction(channel, 'taskbarToggle');
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(resumed, ['second']);
    expect(playback.sessionById('first')!.state.playing, isFalse);

    await _sendDesktopAction(channel, 'taskbarToggle');
    await playback.removeSession('second');
    notifications.attachActions(
      playback: playback,
      resolveSession: notifications.resolveNotificationSession,
      resolveActionSession: () => notifications.notificationActionSession,
      resumeSession: (session) async {
        await playback.resumeSession(session.id);
      },
      setFocusSessionId: (_) {},
      notify: () {},
      syncKeepAlive: () {},
      notifyNotificationChanged: () {},
    );
    resumed.clear();
    await _sendDesktopAction(channel, 'taskbarToggle');
    expect(resumed, ['first'], reason: 'The last paused session was removed');
  });
}

Future<void> _sendDesktopAction(MethodChannel channel, String action) {
  final completer = Completer<void>();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('action', action),
        ),
        (ByteData? data) => completer.complete(),
      );
  return completer.future;
}

final class _RecordingNativeRepository extends NativePlaybackRepository {
  int pauseAllCount = 0;
  int deviceDisconnectCount = 0;
  bool failPauseAll = false;
  List<NativePlaybackSnapshot> pausedSnapshots = const [];

  @override
  Future<bool> handleDeviceDisconnected({bool routeChanged = false}) async {
    deviceDisconnectCount++;
    return false;
  }

  @override
  Future<NativeResult<void>> pauseAll() async {
    pauseAllCount++;
    if (failPauseAll) return const NativeFailure<void>('pause failed');
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() async =>
      NativeSuccess(NativePlaybackBundleSnapshot(sessions: pausedSnapshots));

  @override
  Future<NativeResult<void>> removeSession(String sessionId) async =>
      const NativeSuccess<void>();

  @override
  Future<void> dispose() async {}
}

final class _NoopRuntime implements AppRuntimeLifecycle {
  @override
  Future<void> start() async {}
  @override
  Future<void> initializeSecondaryData() async {}
  @override
  Future<void> enterBackground({bool keepListening = true}) async {}
  @override
  Future<void> resumeForeground() async {}
  @override
  Future<void> dispose({bool fastShutdown = false}) async {}
  @override
  Future<void> handleMemoryPressure() async {}
}
