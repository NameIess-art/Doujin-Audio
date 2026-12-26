import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Orientation, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/logging/app_log_service.dart';
import '../../core/platform/video_display_platform_gateway.dart';
import '../state/app_runtime_providers.dart';

typedef PreferredOrientationsSetter =
    Future<void> Function(List<DeviceOrientation> orientations);
typedef SystemUiModeSetter = Future<void> Function(SystemUiMode mode);

Future<void> _defaultSetPreferredOrientations(
  List<DeviceOrientation> orientations,
) => SystemChrome.setPreferredOrientations(orientations);

Future<void> _defaultSetSystemUiMode(SystemUiMode mode) =>
    SystemChrome.setEnabledSystemUIMode(mode);

class AppOrientationPolicy {
  const AppOrientationPolicy._(this.allowedOrientations);

  static const portrait = AppOrientationPolicy._([
    DeviceOrientation.portraitUp,
  ]);

  static const rotatable = AppOrientationPolicy._([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  static const landscape = AppOrientationPolicy._([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  final List<DeviceOrientation> allowedOrientations;
}

double? _readPlatformShortestSide() {
  final view = WidgetsBinding.instance.platformDispatcher.implicitView;
  if (view == null || view.devicePixelRatio <= 0) return null;
  final logical = view.physicalSize / view.devicePixelRatio;
  if (logical.width <= 0 || logical.height <= 0) return null;
  return logical.shortestSide;
}

final appOrientationControllerProvider = Provider<AppOrientationController>((
  ref,
) {
  final appLifecycle = ref.watch(appLifecyclePlatformServiceProvider);
  return AppOrientationController(
    videoDisplay: ref.watch(videoDisplayPlatformGatewayProvider),
    readShortestSide: _readPlatformShortestSide,
    setSystemUiMode: defaultTargetPlatform == TargetPlatform.android
        ? (mode) => appLifecycle.setImmersiveMode(
            mode == SystemUiMode.immersiveSticky,
          )
        : null,
  );
});

class AppOrientationController {
  static const double tabletShortestSideBreakpoint = 600.0;

  AppOrientationController({
    PreferredOrientationsSetter? setPreferredOrientations,
    SystemUiModeSetter? setSystemUiMode,
    VideoDisplayPlatformGateway? videoDisplay,
    double? Function()? readShortestSide,
  }) : _setPreferredOrientations =
           setPreferredOrientations ?? _defaultSetPreferredOrientations,
       _setSystemUiMode = setSystemUiMode ?? _defaultSetSystemUiMode,
       _videoDisplay = videoDisplay,
       _readShortestSide = readShortestSide;

  final PreferredOrientationsSetter _setPreferredOrientations;
  final SystemUiModeSetter _setSystemUiMode;
  final VideoDisplayPlatformGateway? _videoDisplay;
  final double? Function()? _readShortestSide;
  final Set<int> _fullscreenLeaseIds = <int>{};
  PlatformBrightnessLease? _brightnessLease;
  Future<void>? _brightnessUpdates;
  Future<void>? _fullscreenPlatformUpdates;

  bool _playbackDetailVisible = false;
  Orientation? _bedtimeCanvasOrientation;
  double? _reportedShortestSide;
  int _nextLeaseId = 0;
  AppOrientationPolicy? _appliedOrientation;
  SystemUiMode _appliedSystemUiMode = SystemUiMode.edgeToEdge;

  bool get isVideoFullscreen => _fullscreenLeaseIds.isNotEmpty;
  bool get isImmersiveMode =>
      _appliedSystemUiMode == SystemUiMode.immersiveSticky;

  bool get _isLargeScreen {
    final shortestSide = _reportedShortestSide ?? _readShortestSide?.call();
    return shortestSide != null && shortestSide >= tabletShortestSideBreakpoint;
  }

  Future<void> updateShortestSide(double shortestSide) async {
    if (defaultTargetPlatform == TargetPlatform.windows || shortestSide <= 0) {
      return;
    }
    _reportedShortestSide = shortestSide;
    if (isVideoFullscreen || _appliedOrientation == null) return;
    await _applyPreferredOrientation();
  }

  Future<void> updateTopRoute({
    required bool playbackDetailVisible,
    Orientation? bedtimeCanvasOrientation,
  }) async {
    if (defaultTargetPlatform == TargetPlatform.windows) return;
    _playbackDetailVisible = playbackDetailVisible;
    _bedtimeCanvasOrientation = bedtimeCanvasOrientation;
    if (isVideoFullscreen) return;
    await _applyPreferredOrientation();
    await _applySystemUiMode();
  }

  Future<void> setPlaybackDetailVisible(bool visible) => updateTopRoute(
    playbackDetailVisible: visible,
    bedtimeCanvasOrientation: _bedtimeCanvasOrientation,
  );

  Future<AppVideoFullscreenLease> enterVideoFullscreen({
    bool deferPlatformSetup = false,
  }) async {
    final wasFullscreen = isVideoFullscreen;
    final leaseId = ++_nextLeaseId;
    _fullscreenLeaseIds.add(leaseId);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return AppVideoFullscreenLease._(this, leaseId, usesPlatformControls: false);
    }
    if (!wasFullscreen) {
      _queueFullscreenPlatformUpdate(entering: true);
    }
    if (!deferPlatformSetup) {
      await Future.wait([_fullscreenPlatformUpdates, _brightnessUpdates].nonNulls);
    }
    return AppVideoFullscreenLease._(this, leaseId, usesPlatformControls: true);
  }

  Future<void> _releaseVideoFullscreen(
    int leaseId, {
    required bool usesPlatformControls,
  }) async {
    if (!_fullscreenLeaseIds.remove(leaseId) || isVideoFullscreen) return;
    if (!usesPlatformControls) return;
    _queueFullscreenPlatformUpdate(entering: false);
    await Future.wait([_fullscreenPlatformUpdates, _brightnessUpdates].nonNulls);
  }

  void _queueFullscreenPlatformUpdate({required bool entering}) {
    final previousBrightnessUpdate = _brightnessUpdates;
    final previousPlatformUpdate = _fullscreenPlatformUpdates;
    Future<void> updateBrightness() async {
      if (previousBrightnessUpdate != null) await previousBrightnessUpdate;
      if (isVideoFullscreen != entering) return;
      await _runPlatformUpdate(
        'video_fullscreen_brightness_update_failed',
        entering ? _beginBrightnessControl : _endBrightnessControl,
      );
    }

    Future<void> updatePlatform() async {
      if (previousPlatformUpdate != null) await previousPlatformUpdate;
      if (isVideoFullscreen != entering) return;
      if (entering) {
        await _applyPreferredOrientation();
        await _applySystemUiMode();
      } else {
        await _applySystemUiMode();
        await _applyPreferredOrientation();
      }
    }

    final brightness = _brightnessUpdates = updateBrightness();
    unawaited(brightness.then((_) {
      if (identical(_brightnessUpdates, brightness)) _brightnessUpdates = null;
    }));
    final platform = _fullscreenPlatformUpdates = updatePlatform();
    unawaited(platform.then((_) {
      if (identical(_fullscreenPlatformUpdates, platform)) {
        _fullscreenPlatformUpdates = null;
      }
    }));
  }

  Future<void> _beginBrightnessControl() async {
    final videoDisplay = _videoDisplay;
    if (videoDisplay == null) return;
    if (_brightnessLease != null) {
      await _endBrightnessControl();
      if (_brightnessLease != null) return;
    }
    final result = await videoDisplay.beginBrightnessControl();
    final lease = result.valueOrNull;
    if (lease != null) {
      _brightnessLease = lease;
      return;
    }
    AppLogService.warning(
      'video_fullscreen_brightness_enter_failed: '
      '${result.errorCodeOrNull} ${result.errorOrNull}',
    );
  }

  Future<bool> _setVideoBrightness(int leaseId, double brightness) async {
    final platformLease = _brightnessLease;
    final videoDisplay = _videoDisplay;
    if (!_fullscreenLeaseIds.contains(leaseId) ||
        platformLease == null ||
        videoDisplay == null) {
      return false;
    }
    final result = await videoDisplay.setBrightness(
      platformLease.token,
      brightness.clamp(0.05, 1.0),
    );
    if (result.isOk) return true;
    AppLogService.warning(
      'video_fullscreen_brightness_update_failed: '
      '${result.errorCodeOrNull} ${result.errorOrNull}',
    );
    return false;
  }

  Future<void> _endBrightnessControl() async {
    final platformLease = _brightnessLease;
    final videoDisplay = _videoDisplay;
    if (platformLease == null || videoDisplay == null) return;
    final result = await videoDisplay.endBrightnessControl(platformLease.token);
    if (result.isOk) {
      if (identical(_brightnessLease, platformLease)) {
        _brightnessLease = null;
      }
    } else {
      AppLogService.warning(
        'video_fullscreen_brightness_restore_failed: '
        '${result.errorCodeOrNull} ${result.errorOrNull}',
      );
    }
  }

  Future<void> _applyPreferredOrientation() {
    final policy = switch (_bedtimeCanvasOrientation) {
      Orientation.landscape => AppOrientationPolicy.landscape,
      Orientation.portrait => AppOrientationPolicy.portrait,
      null =>
        isVideoFullscreen || _playbackDetailVisible || _isLargeScreen
            ? AppOrientationPolicy.rotatable
            : AppOrientationPolicy.portrait,
    };
    if (_appliedOrientation == policy) return Future.value();
    _appliedOrientation = policy;
    return _runPlatformUpdate(
      'orientation_preference_update_failed',
      () => _setPreferredOrientations(policy.allowedOrientations),
    );
  }

  Future<void> _applySystemUiMode() {
    if (defaultTargetPlatform == TargetPlatform.windows) return Future.value();
    final mode =
        (isVideoFullscreen ||
            ((_playbackDetailVisible || _bedtimeCanvasOrientation != null) &&
                defaultTargetPlatform == TargetPlatform.android))
        ? SystemUiMode.immersiveSticky
        : SystemUiMode.edgeToEdge;
    if (_appliedSystemUiMode == mode) return Future.value();
    _appliedSystemUiMode = mode;
    return _runPlatformUpdate(
      'system_ui_mode_update_failed',
      () => _setSystemUiMode(mode),
    );
  }

  Future<void> _runPlatformUpdate(
    String event,
    Future<void> Function() update,
  ) async {
    try {
      await update();
    } catch (error, stackTrace) {
      AppLogService.warning(event, error: error, stackTrace: stackTrace);
    }
  }
}

class AppVideoFullscreenLease {
  AppVideoFullscreenLease._(
    this._controller,
    this._leaseId, {
    required bool usesPlatformControls,
  }) : _usesPlatformControls = usesPlatformControls;

  final AppOrientationController _controller;
  final int _leaseId;
  final bool _usesPlatformControls;
  bool _released = false;

  double? get initialBrightness =>
      _released || !_usesPlatformControls
      ? null
      : _controller._brightnessLease?.brightness;

  Future<bool> setBrightness(double brightness) {
    if (_released) return Future<bool>.value(false);
    return _controller._setVideoBrightness(_leaseId, brightness);
  }

  Future<void> release() async {
    if (_released) return;
    _released = true;
    await _controller._releaseVideoFullscreen(
      _leaseId,
      usesPlatformControls: _usesPlatformControls,
    );
  }
}
