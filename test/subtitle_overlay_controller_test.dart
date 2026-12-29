import 'support/test_helpers.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/platform/subtitle_overlay_platform_service.dart';
import 'package:doujin_audio/features/player/application/subtitle_overlay_controller.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'overlay follows independent positions and stops listening to disabled sessions',
    (tester) async {
      const channel = MethodChannel('test.subtitle.overlay.events');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return <String, Object?>{'ok': true, 'value': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final first = _OverlaySession(id: 'a', path: '/music/a.mp3');
      final second = _OverlaySession(id: 'b', path: '/music/b.mp3');
      addTearDown(first.positions.close);
      addTearDown(second.positions.close);
      final subtitles = _CountingSubtitles();
      addTearDown(subtitles.dispose);
      final controller = SubtitleOverlayController(
        platform: SubtitleOverlayPlatformService(channel: channel),
      );
      addTearDown(controller.dispose);
      var targets = [_target(first)];
      controller.attachRuntime(
        enabled: () => true,
        targets: () => targets,
        subtitles: () => subtitles,
        style: () => (
          fontSize: null,
          backgroundColor: null,
          textColor: null,
          backgroundOpacity: null,
          fontFamily: null,
          borderDepth: null,
          language: null,
        ),
      );
      controller.requestRuntimeSync();
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      expect(first.positions.hasListener, isTrue);
      expect(second.positions.hasListener, isFalse);
      final textReads = subtitles.textReads;
      final platformCalls = calls.length;
      await tester.pump(const Duration(seconds: 60));
      expect(subtitles.textReads, textReads);
      expect(calls.length, platformCalls);

      first.emit(const Duration(seconds: 2));
      await tester.pump();
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'a:next'},
        ],
      });
      targets = [_target(first, 'Audio A'), _target(second, 'Audio B')];
      controller.requestRuntimeSync();
      await tester.pump();
      expect(first.positions.hasListener, isTrue);
      expect(second.positions.hasListener, isTrue);
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'a:next', 'source': 'Audio A'},
          {'text': 'b:first', 'source': 'Audio B'},
        ],
      });

      final readsBeforeSecond = subtitles.textReads;
      second.emit(const Duration(seconds: 1));
      await tester.pump();
      expect(subtitles.textReads, readsBeforeSecond + 1);
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'a:next', 'source': 'Audio A'},
          {'text': '', 'source': 'Audio B'},
        ],
      });
      second.emit(const Duration(seconds: 2));
      await tester.pump();
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'a:next', 'source': 'Audio A'},
          {'text': 'b:next', 'source': 'Audio B'},
        ],
      });

      targets = [_target(second)];
      controller.requestRuntimeSync();
      await tester.pump();
      expect(first.positions.hasListener, isFalse);
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'b:next'},
        ],
      });

      subtitles.bilingual = true;
      controller.setDisplayMode(SubtitleDisplayMode.originalOnly);
      await tester.pump();
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'b:source'},
        ],
      });
      controller.setDisplayMode(SubtitleDisplayMode.bilingual);
      await tester.pump();
      expect(calls.last.arguments, {
        'entries': [
          {'text': 'b:source\nb:next'},
        ],
      });

      await tester.runAsync(controller.detachRuntime);
      expect(second.positions.hasListener, isFalse);
      final stoppedCalls = calls.length;
      second.emit(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 60));
      expect(calls.length, stoppedCalls);
    },
  );

  test('overlay permission is only requested on Android', () {
    expect(shouldRequestSubtitleOverlayPermission(isAndroid: true), isTrue);
    expect(shouldRequestSubtitleOverlayPermission(isAndroid: false), isFalse);
  });

  test('detached runtime ignores a late overlay permission result', () async {
    const channel = MethodChannel('test.subtitle.overlay.runtime-race');
    final entered = Completer<void>();
    final release = Completer<void>();
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'canDrawOverlays') {
        entered.complete();
        await release.future;
      }
      return <String, Object?>{'ok': true, 'value': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final controller = SubtitleOverlayController(
      platform: SubtitleOverlayPlatformService(channel: channel),
    );
    addTearDown(controller.dispose);
    controller.attachRuntime(
      enabled: () => true,
      targets: () => [_target(_OverlaySession())],
      subtitles: () =>
          throw StateError('Detached runtime must not load subtitles'),
      style: () => (
        fontSize: null,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
        language: null,
      ),
    );
    controller.requestRuntimeSync();
    await entered.future;
    await controller.detachRuntime();
    release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isNot(contains('startOverlay')));
    expect(calls, isNot(contains('updateStyle')));
    expect(calls, contains('stopOverlay'));
  });

  test(
    'delayed stop is cancellable and uses the injected platform gateway',
    () async {
      const channel = MethodChannel('test.subtitle.overlay');
      final calls = <MethodCall>[];
      mockMethodChannel(channel, (call) async {
            calls.add(call);
            return <String, Object?>{'ok': true, 'value': true};
          });
      void Function()? delayedStop;
      final controller = SubtitleOverlayController(
        platform: SubtitleOverlayPlatformService(channel: channel),
        stopTimerFactory: (duration, callback) {
          final timer = _TestTimer(callback);
          delayedStop = timer.fire;
          return timer;
        },
      );
      addTearDown(controller.dispose);

      expect(await controller.canDrawOverlays(), isTrue);
      await controller.stopOverlay();
      expect(delayedStop, isNotNull);
      expect(await controller.startOverlay(), isTrue);
      delayedStop!();
      await Future<void>.delayed(Duration.zero);

      expect(
        calls.map((call) => call.method),
        containsAllInOrder(<String>['canDrawOverlays', 'startOverlay']),
      );
      expect(calls.where((call) => call.method == 'stopOverlay'), isEmpty);
    },
  );

  test(
    'a stop requested during start prevents a stale overlay restart',
    () async {
      const channel = MethodChannel('test.subtitle.overlay.start-race');
      final startEntered = Completer<void>();
      final releaseStart = Completer<void>();
      var stopCalls = 0;
      mockMethodChannel(channel, (call) async {
            if (call.method == 'startOverlay') {
              startEntered.complete();
              await releaseStart.future;
            } else if (call.method == 'stopOverlay') {
              stopCalls++;
            }
            return <String, Object?>{'ok': true, 'value': true};
          });
      final controller = SubtitleOverlayController(
        platform: SubtitleOverlayPlatformService(channel: channel),
      );
      addTearDown(controller.dispose);

      final start = controller.startOverlay();
      await startEntered.future;
      await controller.stopOverlay(immediate: true);
      releaseStart.complete();

      expect(await start, isFalse);
      expect(stopCalls, 2);
    },
  );

  test(
    'requestRuntimeSync stops a running overlay when runtime becomes disabled',
    () async {
      const channel = MethodChannel('test.subtitle.overlay.disable-sync');
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return <String, Object?>{'ok': true, 'value': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final session = _OverlaySession(id: 'a', path: '/music/a.mp3');
      addTearDown(session.positions.close);
      final subtitles = _CountingSubtitles();
      addTearDown(subtitles.dispose);
      final controller = SubtitleOverlayController(
        platform: SubtitleOverlayPlatformService(channel: channel),
      );
      addTearDown(controller.dispose);
      var enabled = true;
      controller.attachRuntime(
        enabled: () => enabled,
        targets: () => [_target(session)],
        subtitles: () => subtitles,
        style: () => (
          fontSize: null,
          backgroundColor: null,
          textColor: null,
          backgroundOpacity: null,
          fontFamily: null,
          borderDepth: null,
          language: null,
        ),
      );
      controller.requestRuntimeSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, contains('startOverlay'));

      enabled = false;
      controller.requestRuntimeSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls, contains('stopOverlay'));
    },
  );

  testWidgets('runtime retries when the Android overlay declines to start', (
    tester,
  ) async {
    const channel = MethodChannel('test.subtitle.overlay.start-failure');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var startAttempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'ok': true,
        'value': call.method != 'startOverlay' || ++startAttempts > 1,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final session = _OverlaySession(id: 'retry', path: '/music/retry.mp3');
    addTearDown(session.positions.close);
    final subtitles = _CountingSubtitles();
    addTearDown(subtitles.dispose);
    final controller = SubtitleOverlayController(
      platform: SubtitleOverlayPlatformService(channel: channel),
    );
    addTearDown(controller.dispose);
    controller.attachRuntime(
      enabled: () => true,
      targets: () => [_target(session)],
      subtitles: () => subtitles,
      style: () => (
        fontSize: null,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
        language: null,
      ),
    );

    controller.requestRuntimeSync();
    await tester.pump();
    expect(startAttempts, 1);
    expect(session.positions.hasListener, isFalse);

    controller.requestRuntimeSync();
    await tester.pump();
    expect(startAttempts, 2);
    expect(session.positions.hasListener, isTrue);
    await tester.runAsync(controller.detachRuntime);
  });

  test('updateStyle forwards language and re-syncs when language changes', () async {
    const channel = MethodChannel('test.subtitle.overlay.language');
    final styleCalls = <Map<Object?, Object?>>[];
    mockMethodChannel(channel, (call) async {
      if (call.method == 'updateStyle') {
        styleCalls.add(call.arguments as Map<Object?, Object?>);
      }
      return <String, Object?>{'ok': true, 'value': true};
    });
    final session = _OverlaySession(id: 'lang', path: '/music/lang.mp3');
    addTearDown(session.positions.close);
    final subtitles = _CountingSubtitles();
    addTearDown(subtitles.dispose);
    final controller = SubtitleOverlayController(
      platform: SubtitleOverlayPlatformService(channel: channel),
      styleThrottleInterval: Duration.zero,
    );
    addTearDown(controller.dispose);
    var language = 'zh';
    controller.attachRuntime(
      enabled: () => true,
      targets: () => [_target(session)],
      subtitles: () => subtitles,
      style: () => (
        fontSize: 18,
        backgroundColor: '#b3000000',
        textColor: '#ffffffff',
        backgroundOpacity: 0.7,
        fontFamily: '',
        borderDepth: 0.5,
        language: language,
      ),
    );
    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(styleCalls.last['language'], 'zh');

    language = 'ja';
    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(styleCalls.last['language'], 'ja');
    await controller.detachRuntime();
  });

  test('failed subtitle frame and style updates retry on the next sync', () async {
    const channel = MethodChannel('test.subtitle.overlay.retry');
    var failNextFrame = true;
    var failNextStyle = true;
    var frameCalls = 0;
    var styleCalls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'updateSubtitle') {
        frameCalls++;
        if (failNextFrame) {
          failNextFrame = false;
          return <String, Object?>{
            'ok': false,
            'errorCode': 'platform_error',
            'error': 'transient failure',
          };
        }
      }
      if (call.method == 'updateStyle') {
        styleCalls++;
        if (failNextStyle) {
          failNextStyle = false;
          return <String, Object?>{
            'ok': false,
            'errorCode': 'platform_error',
            'error': 'transient failure',
          };
        }
      }
      return <String, Object?>{'ok': true, 'value': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final session = _OverlaySession(id: 'a', path: '/music/a.mp3');
    addTearDown(session.positions.close);
    final subtitles = _CountingSubtitles();
    addTearDown(subtitles.dispose);
    final controller = SubtitleOverlayController(
      platform: SubtitleOverlayPlatformService(channel: channel),
      styleThrottleInterval: Duration.zero,
    );
    addTearDown(controller.dispose);
    controller.attachRuntime(
      enabled: () => true,
      targets: () => [_target(session)],
      subtitles: () => subtitles,
      style: () => (
        fontSize: 20,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
        language: 'zh',
      ),
    );

    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(styleCalls, 1);
    expect(frameCalls, 1);

    // Same style and same subtitle text must retry because the first send failed.
    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(styleCalls, 2);
    expect(frameCalls, 2);

    // Once succeeded, identical style and subtitle remain deduplicated.
    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(styleCalls, 2);
    expect(frameCalls, 2);

    await controller.detachRuntime();
  });

  test('serialized platform queue drops superseded frames before stopOverlay', () async {
    const channel = MethodChannel('test.subtitle.overlay.serial');
    final firstFrameCompleter = Completer<void>();
    final methods = <String>[];
    final frames = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      if (call.method == 'updateSubtitle') {
        frames.add(call.arguments);
        if (frames.length == 1) {
          await firstFrameCompleter.future;
        }
      }
      return <String, Object?>{'ok': true, 'value': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final session = _OverlaySession(id: 'a', path: '/music/a.mp3');
    addTearDown(session.positions.close);
    final subtitles = _CountingSubtitles();
    addTearDown(subtitles.dispose);
    final controller = SubtitleOverlayController(
      platform: SubtitleOverlayPlatformService(channel: channel),
      styleThrottleInterval: Duration.zero,
    );
    addTearDown(controller.dispose);
    controller.attachRuntime(
      enabled: () => true,
      targets: () => [_target(session)],
      subtitles: () => subtitles,
      style: () => (
        fontSize: null,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
        language: null,
      ),
    );

    controller.requestRuntimeSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(frames, hasLength(1));

    // Queue a second frame while the first is in flight, then immediately stop.
    session.emit(const Duration(seconds: 2));
    final stopping = controller.stopRuntime(immediate: true);
    firstFrameCompleter.complete();
    await stopping;

    // The superseded frame must NOT be sent after stopRuntime, and stopOverlay is last.
    expect(frames, hasLength(1));
    expect(methods.last, 'stopOverlay');
  });

  test(
    'windowsOverlayWidthChanges supports independent channels, shared listeners, and re-subscribing a cached stream',
    () async {
      const channelA = MethodChannel('test.subtitle.overlay.width-a');
      const channelB = MethodChannel('test.subtitle.overlay.width-b');
      final serviceA = SubtitleOverlayPlatformService(
        channel: channelA,
        isWindowsOverride: true,
      );
      final serviceB = SubtitleOverlayPlatformService(
        channel: channelB,
        isWindowsOverride: true,
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final receivedA1 = <double>[];
      final receivedA2 = <double>[];
      final receivedB = <double>[];

      // Accessing the getter without listening stays lazy.
      final cachedStreamA = serviceA.windowsOverlayWidthChanges;
      final subA1 = cachedStreamA.listen(receivedA1.add);
      final subA2 = serviceA.windowsOverlayWidthChanges.listen(receivedA2.add);
      final subB = serviceB.windowsOverlayWidthChanges.listen(receivedB.add);

      Future<void> emitWidth(MethodChannel channel, Object? width) async {
        final data = const StandardMethodCodec().encodeMethodCall(
          MethodCall('windowWidthChanged', width),
        );
        await messenger.handlePlatformMessage(channel.name, data, (_) {});
      }

      await emitWidth(channelA, 480.0);
      await emitWidth(channelB, 720.0);
      expect(receivedA1, [480.0]);
      expect(receivedA2, [480.0]);
      expect(receivedB, [720.0]);

      // Cancelling one shared listener leaves the other active.
      await subA1.cancel();
      await emitWidth(channelA, 500.0);
      expect(receivedA1, [480.0]);
      expect(receivedA2, [480.0, 500.0]);

      await subA2.cancel();
      await subB.cancel();

      // Re-subscribing the same cached Stream object re-registers cleanly.
      final receivedAfterCancel = <double>[];
      final subA3 = cachedStreamA.listen(receivedAfterCancel.add);
      await emitWidth(channelA, 540.0);
      expect(receivedAfterCancel, [540.0]);
      await subA3.cancel();
    },
  );
}

SubtitleOverlayTarget _target(PlaybackSession session, [String? source]) => (
  session: session,
  trackPath: session.currentTrackPath,
  source: source,
  ready: true,
);

final class _TestTimer implements Timer {
  _TestTimer(this._callback);

  final void Function() _callback;
  bool _active = true;

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() {
    _active = false;
  }
}

class _OverlaySession implements PlaybackSession {
  _OverlaySession({this.id = 'session', String path = '/music/track.mp3'})
    : currentTrackPath = path;

  @override
  final String id;
  @override
  final String currentTrackPath;
  final positions = StreamController<Duration>.broadcast(sync: true);
  @override
  Duration position = Duration.zero;
  @override
  Stream<Duration> get positionStream => positions.stream;

  void emit(Duration value) {
    position = value;
    positions.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CountingSubtitles extends PlaybackSubtitleService {
  _CountingSubtitles() : super(trackResolver: (_) => null);

  int textReads = 0;
  bool bilingual = false;

  @override
  SubtitleTrack trackSync(String trackPath) {
    textReads++;
    final name = trackPath.contains('/a.') ? 'a' : 'b';
    return SubtitleTrack(
      sourcePath: trackPath,
      cues: [
        SubtitleCue(
          start: Duration.zero,
          end: const Duration(seconds: 1),
          text: '$name:first',
        ),
        SubtitleCue(
          start: const Duration(seconds: 2),
          end: const Duration(hours: 1),
          text: '$name:next',
          originalText: bilingual ? '$name:source' : null,
        ),
      ],
    );
  }
}
