import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'app_platform.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

typedef SubtitleOverlayEntry = ({String text, String? source});

class SubtitleOverlayPlatformService {
  SubtitleOverlayPlatformService({
    MethodChannel? channel,
    @visibleForTesting bool? isAndroidOverride,
    @visibleForTesting bool? isWindowsOverride,
  }) : _channel = channel ?? const MethodChannel(SubtitleOverlayChannel.name),
       _client = PlatformMethodClient(
         channel ?? const MethodChannel(SubtitleOverlayChannel.name),
       ),
       _isAndroidOverride = isAndroidOverride,
       _isWindowsOverride = isWindowsOverride;

  final MethodChannel _channel;
  final PlatformMethodClient _client;
  final bool? _isAndroidOverride;
  final bool? _isWindowsOverride;

  bool get _isAndroid => _isAndroidOverride ?? AppPlatform.isAndroid;
  bool get _isWindows => _isWindowsOverride ?? AppPlatform.isWindows;

  Future<double?> getWindowsOverlayWidth() async {
    if (!_isWindows) return null;
    final result = await _client.invoke<double>(
      SubtitleOverlayMethod.getWindowWidth,
      decode: (value) => (value as num).toDouble(),
    );
    if (result.isFailure) return null;
    final width = result.valueOrNull;
    if (width == null || !width.isFinite || width < 160.0) return null;
    return width;
  }

  Stream<double> get windowsOverlayWidthChanges {
    if (!_isWindows) return const Stream<double>.empty();
    return _WindowsOverlayWidthStream(_channel);
  }

  Future<bool> canDrawOverlays() {
    return _invokeBool(SubtitleOverlayMethod.canDrawOverlays);
  }

  Future<bool> openOverlaySettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(SubtitleOverlayMethod.openOverlaySettings);
  }

  Future<bool> startOverlay() {
    return _invokeBool(SubtitleOverlayMethod.startOverlay);
  }

  Future<void> stopOverlay() {
    return _invokeBestEffort(SubtitleOverlayMethod.stopOverlay);
  }

  Future<bool> updateSubtitle(List<SubtitleOverlayEntry> entries) {
    return _invokeCommandOk(
      SubtitleOverlayMethod.updateSubtitle,
      <String, Object?>{
        'entries': [
          for (final entry in entries)
            <String, Object?>{'text': entry.text, 'source': ?entry.source},
        ],
      },
    );
  }

  Future<bool> updateStyle(Map<String, Object?> style) {
    final arguments = Map<String, Object?>.of(style);
    const ranges = <String, (double, double)>{
      'fontSize': (10, 100),
      'backgroundOpacity': (0, 1),
      'borderDepth': (0, 8),
    };
    for (final entry in ranges.entries) {
      if (!style.containsKey(entry.key)) continue;
      final value = style[entry.key];
      final (minimum, maximum) = entry.value;
      if (value is! num ||
          !value.isFinite ||
          value < minimum ||
          value > maximum) {
        throw ArgumentError.value(
          value,
          entry.key,
          'Invalid subtitle style value',
        );
      }
      arguments[entry.key] = value.toDouble();
    }
    return _invokeCommandOk(SubtitleOverlayMethod.updateStyle, arguments);
  }

  Future<bool> _invokeBool(String method) async {
    final result = await _client.invoke<bool>(
      method,
      decode: (value) => value as bool,
    );
    _logFailure(method, result);
    return result.valueOrNull ?? false;
  }

  Future<void> _invokeBestEffort(String method, [Object? arguments]) async {
    await _invokeCommandOk(method, arguments);
  }

  Future<bool> _invokeCommandOk(String method, [Object? arguments]) async {
    final result = await _client.invoke<Object?>(
      method,
      arguments: arguments,
      decode: (value) => value,
    );
    _logFailure(method, result);
    return result.isOk;
  }

  void _logFailure<T>(String method, NativeResult<T> result) {
    if (result case NativeFailure<T>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'subtitle_overlay_method_failed method=$method code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
  }
}

final class _WindowsOverlayWidthStream extends Stream<double> {
  const _WindowsOverlayWidthStream(this._channel);

  final MethodChannel _channel;

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<double> listen(
    void Function(double event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final hub = _WindowsOverlayWidthHub.acquire(_channel);
    return hub.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

final class _WindowsOverlayWidthHub {
  _WindowsOverlayWidthHub(this._channel, this._key) {
    _controller = StreamController<double>.broadcast(
      onListen: _attach,
      onCancel: _detach,
    );
  }

  static final Map<(String, BinaryMessenger), _WindowsOverlayWidthHub> _hubs =
      <(String, BinaryMessenger), _WindowsOverlayWidthHub>{};

  static _WindowsOverlayWidthHub acquire(MethodChannel channel) {
    final key = (channel.name, channel.binaryMessenger);
    return _hubs.putIfAbsent(
      key,
      () => _WindowsOverlayWidthHub(channel, key),
    );
  }

  final MethodChannel _channel;
  final (String, BinaryMessenger) _key;
  late final StreamController<double> _controller;

  StreamSubscription<double> listen(
    void Function(double event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _controller.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  void _attach() {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  void _detach() {
    _channel.setMethodCallHandler(null);
    if (identical(_hubs[_key], this)) {
      _hubs.remove(_key);
    }
    unawaited(_controller.close());
  }

  Future<Object?> _handleMethodCall(MethodCall call) async {
    if (call.method == SubtitleOverlayMethod.windowWidthChanged) {
      final raw = call.arguments;
      if (raw is num && raw.isFinite && raw >= 160.0) {
        _controller.add(raw.toDouble());
      }
    }
    return null;
  }
}
