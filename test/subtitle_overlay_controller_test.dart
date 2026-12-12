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
    'paused overlay has no polling and follows only its target stream',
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
      var selected = first;
      String? source;
      controller.attachRuntime(
        enabled: () => true,
        session: () => selected,
        source: () => source,
        subtitles: () => subtitles,
        style: () => (
          fontSize: null,
          backgroundColor: null,
          textColor: null,
          backgroundOpacity: null,
          fontFamily: null,
          borderDepth: null,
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
      expect(calls.last.arguments, {'text': 'a:next'});
      selected = second;
      source = 'Audio B';
      controller.requestRuntimeSync();
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      expect(first.positions.hasListener, isFalse);
      expect(second.positions.hasListener, isTrue);
      expect(calls.last.arguments, {'text': 'b:first', 'source': 'Audio B'});
      final switchedCalls = calls.length;
      first.emit(const Duration(seconds: 3));
      await tester.pump();
      expect(calls.length, switchedCalls);
      second.emit(const Duration(seconds: 1));
      await tester.pump();
      expect(calls.last.arguments, {'text': '', 'source': 'Audio B'});
      second.emit(const Duration(seconds: 2));
      await tester.pump();
      expect(calls.last.arguments, {'text': 'b:next', 'source': 'Audio B'});
      source = null;
      controller.requestRuntimeSync();
      await tester.pump();
      expect(calls.last.arguments, {'text': 'b:next'});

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
      session: () => _OverlaySession(),
      subtitles: () =>
          throw StateError('Detached runtime must not load subtitles'),
      style: () => (
        fontSize: null,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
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
        session: () => session,
        subtitles: () => subtitles,
        style: () => (
          fontSize: null,
          backgroundColor: null,
          textColor: null,
          backgroundOpacity: null,
          fontFamily: null,
          borderDepth: null,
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
      session: () => session,
      subtitles: () => subtitles,
      style: () => (
        fontSize: null,
        backgroundColor: null,
        textColor: null,
        backgroundOpacity: null,
        fontFamily: null,
        borderDepth: null,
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
}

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
  @override
  ({String? text, Future<SubtitleTrack?>? loading}) readPlaybackSubtitle(
    String trackPath,
    Duration position, {
    bool loadIfMissing = true,
    bool loadOnTrackChange = false,
    bool automatic = true,
  }) {
    textReads++;
    final name = trackPath.contains('/a.') ? 'a' : 'b';
    return (
      text: position.inSeconds == 1
          ? null
          : '$name:${position.inSeconds >= 2 ? 'next' : 'first'}',
      loading: null,
    );
  }
}
