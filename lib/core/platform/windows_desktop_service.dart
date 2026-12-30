import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channels.dart';
import 'platform_method_client.dart';
import 'windows_floating_player_geometry.dart';

@immutable
class WindowsAudioOutputDevice {
  const WindowsAudioOutputDevice({
    required this.id,
    required this.name,
    required this.isHeadphone,
    required this.isDefault,
  });

  final String id;
  final String name;
  final bool isHeadphone;
  final bool isDefault;

  @override
  bool operator ==(Object other) =>
      other is WindowsAudioOutputDevice &&
      other.id == id &&
      other.name == name &&
      other.isHeadphone == isHeadphone &&
      other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(id, name, isHeadphone, isDefault);
}

/// Windows shell events enter the existing application runtime through this gateway.
class WindowsDesktopService {
  WindowsDesktopService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(WindowsDesktopChannel.name);

  static final instance = WindowsDesktopService();
  final MethodChannel _channel;
  final _maximized = ValueNotifier(false);
  final _maximizeButtonState = ValueNotifier('normal');
  final _windowResizing = ValueNotifier(false);
  ValueListenable<bool> get windowResizing => _windowResizing;
  final _dragging = ValueNotifier(false);
  ValueListenable<bool> get floatingPlayerDragging => _dragging;
  final _floatingPlayer = ValueNotifier(false);
  ValueListenable<bool> get maximized => _maximized;
  ValueListenable<String> get maximizeButtonState => _maximizeButtonState;
  ValueListenable<bool> get floatingPlayer => _floatingPlayer;

  Future<void> attach(Future<void> Function(String action) onAction) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'action' && call.arguments is String) {
        await onAction(call.arguments as String);
      } else if (call.method == 'windowMaximized' && call.arguments is bool) {
        _maximized.value = call.arguments as bool;
      } else if (call.method == 'captionButtonState' &&
          call.arguments is String) {
        _maximizeButtonState.value = call.arguments as String;
      } else if (call.method == 'windowResizing' && call.arguments is bool) {
        _windowResizing.value = call.arguments as bool;
      } else if (call.method == 'floatingPlayer' && call.arguments is bool) {
        _floatingPlayer.value = call.arguments as bool;
        if (!_floatingPlayer.value) _dragging.value = false;
        if (_floatingPlayer.value) _maximizeButtonState.value = 'normal';
      } else if (call.method == 'floatingPlayerDragging' &&
          call.arguments is bool) {
        _dragging.value = call.arguments as bool;
      }
    });
    await _channel.invokeMethod<void>('ready');
  }

  Future<void> setCloseToTray(bool enabled) =>
      _channel.invokeMethod<void>('setCloseToTray', {'enabled': enabled});

  Future<void> setLaunchAtStartup(bool enabled) =>
      _channel.invokeMethod<void>('setLaunchAtStartup', {'enabled': enabled});

  Future<bool> getLaunchAtStartup() async =>
      await _channel.invokeMethod<bool>('getLaunchAtStartup') ??
      (throw const FormatException('Missing Windows startup status'));

  Future<void> setTrayLabels(Map<String, String> labels) =>
      _channel.invokeMethod<void>('setTrayLabels', labels);

  Future<void> setTrayState({
    required String tooltip,
    required bool muted,
    required bool privatePlayback,
    required String timer,
    bool? subtitleEnabled,
  }) => _channel.invokeMethod<void>('setTrayState', {
    'tooltip': tooltip,
    'muted': muted,
    'privatePlayback': privatePlayback,
    'timer': timer,
    'subtitleEnabled': ?subtitleEnabled,
  });

  Future<void> setTimeline({
    required int revision,
    required int positionMs,
    required int durationMs,
    required bool playing,
  }) => _channel.invokeMethod<void>('setTimeline', {
    'revision': revision,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'playing': playing,
  });

  Future<void> setFullscreen(bool enabled) =>
      _channel.invokeMethod<void>('setFullscreen', {'enabled': enabled});

  Future<void> setFloatingPlayer(bool enabled) async {
    if (enabled) _floatingPlayer.value = true;
    try {
      await _channel.invokeMethod<void>('setFloatingPlayer', {
        'enabled': enabled,
        if (enabled) ...{
          'width': FloatingPlayerGeometry.width,
          'collapsedHeight': FloatingPlayerGeometry.collapsedHeight,
          'expandedHeight': FloatingPlayerGeometry.expandedHeight,
          'maxHeight': FloatingPlayerGeometry.maxHeight,
          'expandedRadius': FloatingPlayerGeometry.expandedRadius,
        },
      });
    } catch (_) {
      if (enabled) _floatingPlayer.value = false;
      rethrow;
    }
  }

  Future<void> setFloatingPlayerHeight(int height) => _channel
      .invokeMethod<void>('setFloatingPlayerHeight', {'height': height});

  Future<void> setCaptionVisible(bool visible) =>
      _channel.invokeMethod<void>('setCaptionVisible', {'visible': visible});

  Future<void> runWindowCommand(WindowsWindowCommand command) =>
      _channel.invokeMethod<void>('windowCommand', {'command': command.name});

  static const audioOutputTimeout = Duration(seconds: 3);

  Future<List<WindowsAudioOutputDevice>> listAudioOutputs() async {
    final devices = await _readAudioOutputs();
    if (devices == null) throw StateError('Audio output enumeration failed');
    return devices;
  }

  Future<List<WindowsAudioOutputDevice>?> tryListAudioOutputs() =>
      _readAudioOutputs().timeout(audioOutputTimeout, onTimeout: () => null);

  Future<List<WindowsAudioOutputDevice>?> _readAudioOutputs() {
    return PlatformMethodClient(_channel)
        .invoke<List<WindowsAudioOutputDevice>>(
          'listAudioOutputs',
          decode: (value) => (value as List).map((entry) {
            final map = entry as Map;
            final id = (map['id'] as String).trim();
            if (id.isEmpty || id == 'wasapi/') {
              throw const FormatException('Missing audio device ID');
            }
            return WindowsAudioOutputDevice(
              id: id.startsWith('wasapi/') ? id : 'wasapi/$id',
              name: map['name'] as String,
              isHeadphone: map['isHeadphone'] as bool,
              isDefault: map['isDefault'] as bool,
            );
          }).toList(growable: false),
        )
        .then((result) => result.valueOrNull);
  }

  Future<String?> headphoneOutput() async {
    final id = await PlatformMethodClient(_channel)
        .invoke<String>('headphoneOutput', decode: (value) => value as String)
        .then((result) => result.valueOrNull)
        .timeout(const Duration(seconds: 3), onTimeout: () => null);
    return id == null || id.isEmpty ? null : 'wasapi/$id';
  }

  /// Generates a bounded JPEG thumbnail in-process via Win32 WIC on the runner's
  /// background thread pool. Returns `false` if WIC cannot decode the source.
  Future<bool> createImageThumbnail({
    required String source,
    required String destination,
    required int maxEdge,
    int quality = 88,
  }) async {
    final result = await PlatformMethodClient(_channel).invoke<bool>(
      'createImageThumbnail',
      arguments: <String, Object>{
        'source': source,
        'destination': destination,
        'maxEdge': maxEdge,
        'quality': quality,
      },
      decode: (value) => value == true,
    );
    return result.valueOrNull == true;
  }

  Future<Map<String, bool>> getHotkeyStatus() async {
    final status = await _channel.invokeMapMethod<String, bool>(
      'getHotkeyStatus',
    );
    if (status == null) {
      throw const FormatException('Missing Windows hotkey registration status');
    }
    return status;
  }

  Future<void> exit() => _channel.invokeMethod<void>('exit');
}
