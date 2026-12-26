import 'support/test_helpers.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/presentation/app_orientation_controller.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/platform/video_display_platform_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows playback detail and video fullscreen leave the window frame alone',
    (tester) async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('doujin_audio/windows_desktop');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final controller = AppOrientationController(
        setPreferredOrientations: (value) async =>
            calls.add(MethodCall('orientation', value)),
        setSystemUiMode: (value) async =>
            calls.add(MethodCall('system_ui', value)),
      );
      await controller.setPlaybackDetailVisible(true);
      final first = await controller.enterVideoFullscreen();
      final second = await controller.enterVideoFullscreen();
      expect(first.initialBrightness, isNull);
      expect(controller.isVideoFullscreen, isTrue);
      await first.release();
      expect(controller.isVideoFullscreen, isTrue);
      await second.release();
      expect(controller.isVideoFullscreen, isFalse);
      await controller.setPlaybackDetailVisible(false);
      expect(calls, isEmpty);
    },
    variant: kWindowsPlatform,
  );
  test(
    'fullscreen allows rotation and restores the current phone page on release',
    () async {
      final orientationCalls = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (orientations) async {
          orientationCalls.add(List<DeviceOrientation>.of(orientations));
        },
        setSystemUiMode: (mode) async => uiModeCalls.add(mode),
      );

      await controller.updateTopRoute(playbackDetailVisible: false);
      final lease = await controller.enterVideoFullscreen();
      await controller.setPlaybackDetailVisible(true);

      expect(orientationCalls, <List<DeviceOrientation>>[
        AppOrientationPolicy.portrait.allowedOrientations,
        AppOrientationPolicy.rotatable.allowedOrientations,
      ]);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await lease.release();

      expect(orientationCalls, hasLength(2));
      expect(uiModeCalls.last, SystemUiMode.immersiveSticky);

      await controller.setPlaybackDetailVisible(false);
      expect(
        orientationCalls.last,
        AppOrientationPolicy.portrait.allowedOrientations,
      );
      expect(uiModeCalls.last, SystemUiMode.edgeToEdge);
    },
  );

  test(
    'playback detail hides status bar on Android and restores edgeToEdge on dismiss',
    () async {
      final uiModeCalls = <SystemUiMode>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (_) async {},
        setSystemUiMode: (mode) async => uiModeCalls.add(mode),
      );

      await controller.setPlaybackDetailVisible(true);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await controller.setPlaybackDetailVisible(false);
      expect(uiModeCalls, <SystemUiMode>[
        SystemUiMode.immersiveSticky,
        SystemUiMode.edgeToEdge,
      ]);
    },
  );

  test(
    'landscape bedtime canvas preserves orientation and keeps bars hidden',
    () async {
      final orientations = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (value) async => orientations.add(value),
        setSystemUiMode: (mode) async => uiModeCalls.add(mode),
      );

      await controller.updateTopRoute(playbackDetailVisible: true);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await controller.updateTopRoute(
        playbackDetailVisible: false,
        bedtimeCanvasOrientation: Orientation.landscape,
      );
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await controller.updateTopRoute(playbackDetailVisible: true);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await controller.updateTopRoute(playbackDetailVisible: false);
      expect(orientations, [
        AppOrientationPolicy.rotatable.allowedOrientations,
        AppOrientationPolicy.landscape.allowedOrientations,
        AppOrientationPolicy.rotatable.allowedOrientations,
        AppOrientationPolicy.portrait.allowedOrientations,
      ]);
      expect(uiModeCalls, <SystemUiMode>[
        SystemUiMode.immersiveSticky,
        SystemUiMode.edgeToEdge,
      ]);
    },
  );

  test(
    'portrait bedtime canvas stays vertical and hides the system bars',
    () async {
      final orientations = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (value) async => orientations.add(value),
        setSystemUiMode: (mode) async => uiModeCalls.add(mode),
      );

      await controller.updateTopRoute(
        playbackDetailVisible: false,
        bedtimeCanvasOrientation: Orientation.portrait,
      );
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await controller.updateTopRoute(playbackDetailVisible: false);
      expect(orientations, [AppOrientationPolicy.portrait.allowedOrientations]);
      expect(uiModeCalls, <SystemUiMode>[
        SystemUiMode.immersiveSticky,
        SystemUiMode.edgeToEdge,
      ]);
    },
  );

  test(
    'phone rotation is scoped to the visible playback detail page',
    () async {
      final calls = <List<DeviceOrientation>>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (value) async => calls.add(value),
      );
      await controller.updateTopRoute(playbackDetailVisible: false);
      await controller.updateTopRoute(playbackDetailVisible: false);
      await controller.setPlaybackDetailVisible(true);
      await controller.setPlaybackDetailVisible(true);
      await controller.setPlaybackDetailVisible(false);
      expect(calls, [
        AppOrientationPolicy.portrait.allowedOrientations,
        AppOrientationPolicy.rotatable.allowedOrientations,
        AppOrientationPolicy.portrait.allowedOrientations,
      ]);
    },
  );

  test('fullscreen restores portrait on return to an ordinary page', () async {
    final calls = <List<DeviceOrientation>>[];
    final controller = AppOrientationController(
      setPreferredOrientations: (value) async => calls.add(value),
      setSystemUiMode: (_) async {},
    );
    await controller.updateTopRoute(playbackDetailVisible: true);
    final lease = await controller.enterVideoFullscreen();
    await controller.updateTopRoute(playbackDetailVisible: false);
    await lease.release();
    expect(calls, [
      AppOrientationPolicy.rotatable.allowedOrientations,
      AppOrientationPolicy.portrait.allowedOrientations,
    ]);
  });

  test(
    'nested fullscreen leases restore only after the final release',
    () async {
      final orientationCalls = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = AppOrientationController(
        setPreferredOrientations: (orientations) async {
          orientationCalls.add(List<DeviceOrientation>.of(orientations));
        },
        setSystemUiMode: (mode) async => uiModeCalls.add(mode),
      );

      final first = await controller.enterVideoFullscreen();
      final second = await controller.enterVideoFullscreen();
      await first.release();

      expect(controller.isVideoFullscreen, isTrue);
      expect(orientationCalls, hasLength(1));
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      await second.release();
      await second.release();

      expect(controller.isVideoFullscreen, isFalse);
      expect(orientationCalls, hasLength(2));
      expect(uiModeCalls.last, SystemUiMode.edgeToEdge);
    },
  );

  test('fullscreen lease owns brightness until the final release', () async {
    final display = _RecordingVideoDisplayGateway();
    final controller = AppOrientationController(
      setPreferredOrientations: (_) async {},
      setSystemUiMode: (_) async {},
      videoDisplay: display,
    );

    final first = await controller.enterVideoFullscreen();
    final second = await controller.enterVideoFullscreen();

    expect(first.initialBrightness, 0.65);
    expect(second.initialBrightness, 0.65);
    expect(display.beginCalls, 1);
    expect(await first.setBrightness(0.8), isTrue);
    expect(display.brightnessValues, <double>[0.8]);

    await first.release();
    expect(display.endTokens, isEmpty);
    expect(await first.setBrightness(0.4), isFalse);

    await second.release();
    expect(display.endTokens, <String>['brightness-token']);
    expect(await second.setBrightness(0.4), isFalse);
  });

  test(
    'fullscreen route can acquire a lease before native setup finishes',
    () async {
      final brightnessReady = Completer<void>();
      final orientationReady = Completer<void>();
      final display = _RecordingVideoDisplayGateway(
        beginWait: brightnessReady.future,
      );
      final controller = AppOrientationController(
        setPreferredOrientations: (_) => orientationReady.future,
        setSystemUiMode: (_) async {},
        videoDisplay: display,
      );

      final lease = await controller.enterVideoFullscreen(
        deferPlatformSetup: true,
      );
      expect(controller.isVideoFullscreen, isTrue);
      expect(lease.initialBrightness, isNull);
      expect(display.beginCalls, 1);
      final release = lease.release();
      expect(controller.isVideoFullscreen, isFalse);
      brightnessReady.complete();
      orientationReady.complete();
      await release;
      expect(display.endTokens, ['brightness-token']);
    },
  );

  test(
    'failed brightness restoration is retried before the next lease',
    () async {
      final display = _RecordingVideoDisplayGateway(endFailuresRemaining: 1);
      final controller = AppOrientationController(
        setPreferredOrientations: (_) async {},
        setSystemUiMode: (_) async {},
        videoDisplay: display,
      );

      final first = await controller.enterVideoFullscreen();
      await first.release();
      expect(display.endTokens, <String>['brightness-token']);

      final second = await controller.enterVideoFullscreen();
      expect(display.endTokens, <String>[
        'brightness-token',
        'brightness-token',
      ]);
      expect(display.beginCalls, 2);
      await second.release();
    },
  );

  test(
    'tablets and unfolded foldables allow default rotation while respecting bedtime locks',
    () async {
      final orientations = <List<DeviceOrientation>>[];
      var shortestSide = 680.0;
      final controller = AppOrientationController(
        readShortestSide: () => shortestSide,
        setPreferredOrientations: (value) async =>
            orientations.add(List<DeviceOrientation>.of(value)),
        setSystemUiMode: (_) async {},
      );

      await controller.updateTopRoute(playbackDetailVisible: false);
      expect(
        orientations.last,
        AppOrientationPolicy.rotatable.allowedOrientations,
      );
      expect(controller.isImmersiveMode, isFalse);

      // Folding back to phone width restores portrait lock.
      shortestSide = 380.0;
      await controller.updateShortestSide(380.0);
      expect(
        orientations.last,
        AppOrientationPolicy.portrait.allowedOrientations,
      );

      // Unfolding restores rotatable policy.
      shortestSide = 680.0;
      await controller.updateShortestSide(680.0);
      expect(
        orientations.last,
        AppOrientationPolicy.rotatable.allowedOrientations,
      );

      // Explicit bedtime canvas lock overrides large-screen rotatable.
      await controller.updateTopRoute(
        playbackDetailVisible: false,
        bedtimeCanvasOrientation: Orientation.portrait,
      );
      expect(
        orientations.last,
        AppOrientationPolicy.portrait.allowedOrientations,
      );
      expect(controller.isImmersiveMode, isTrue);

      await controller.updateTopRoute(playbackDetailVisible: false);
      expect(
        orientations.last,
        AppOrientationPolicy.rotatable.allowedOrientations,
      );
      expect(controller.isImmersiveMode, isFalse);
    },
  );
}

final class _RecordingVideoDisplayGateway
    implements VideoDisplayPlatformGateway {
  _RecordingVideoDisplayGateway({
    this.endFailuresRemaining = 0,
    this.beginWait,
  });

  int endFailuresRemaining;
  final Future<void>? beginWait;
  int beginCalls = 0;
  final brightnessValues = <double>[];
  final endTokens = <String>[];

  @override
  Future<NativeResult<PlatformBrightnessLease>> beginBrightnessControl() async {
    beginCalls++;
    await beginWait;
    return const NativeSuccess<PlatformBrightnessLease>(
      PlatformBrightnessLease(token: 'brightness-token', brightness: 0.65),
    );
  }

  @override
  Future<NativeResult<void>> setBrightness(
    String token,
    double brightness,
  ) async {
    expect(token, 'brightness-token');
    brightnessValues.add(brightness);
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> endBrightnessControl(String token) async {
    endTokens.add(token);
    if (endFailuresRemaining > 0) {
      endFailuresRemaining--;
      return const NativeFailure<void>(
        'restore failed',
        code: NativeErrorCode.platformError,
      );
    }
    return const NativeSuccess<void>();
  }
}
